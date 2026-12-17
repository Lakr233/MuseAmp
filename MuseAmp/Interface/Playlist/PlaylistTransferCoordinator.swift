import MuseAmpDatabaseKit
import UIKit
import UniformTypeIdentifiers

@MainActor
final class PlaylistTransferCoordinator: NSObject {
    private weak var viewController: UIViewController?
    private let environment: AppEnvironment

    private var playlistStore: PlaylistStore {
        environment.playlistStore
    }

    var onImportCompleted: (Playlist) -> Void = { _ in }

    /// Imports waiting for the one whose alerts show now; each starts once
    /// the one before is done with, so their alerts never meet.
    private var pendingImports: [(Result<PlaylistTransferDocument, any Error>, String, @MainActor () -> Void)] = []
    private var isImporting = false

    init(viewController: UIViewController?, environment: AppEnvironment) {
        self.viewController = viewController
        self.environment = environment
    }

    func presentImportPicker() {
        guard let viewController else { return }
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [UTType(exportedAs: PlaylistTransferFileType.identifier, conformingTo: .json)],
        )
        picker.delegate = self
        picker.allowsMultipleSelection = false
        viewController.presentOnTop(picker, animated: true)
    }

    /// Imports the files one after another, then calls `completion`.
    func handleImportedFiles(_ urls: [URL], completion: @escaping @MainActor () -> Void = {}) {
        guard let last = urls.last else {
            completion()
            return
        }
        for url in urls.dropLast() {
            handleImportedFile(url)
        }
        handleImportedFile(last, completion: completion)
    }

    /// Reads the file now and imports it once the imports before it are
    /// done with: its alerts, and the merge picker, are gone. Then
    /// `completion`.
    func handleImportedFile(_ url: URL, completion: @escaping @MainActor () -> Void = {}) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let document = Result { try PlaylistTransferDocument.decoded(from: Data(contentsOf: url)) }
        pendingImports.append((document, url.lastPathComponent, completion))
        importNext()
    }

    private func importNext() {
        guard !isImporting, !pendingImports.isEmpty else {
            return
        }
        let (document, fileName, completion) = pendingImports.removeFirst()
        isImporting = true
        importDocument(document, fileName: fileName) { [weak self] in
            completion()
            self?.isImporting = false
            self?.importNext()
        }
    }

    private func importDocument(
        _ document: Result<PlaylistTransferDocument, any Error>,
        fileName: String,
        done: @escaping @MainActor () -> Void,
    ) {
        do {
            let document = try document.get()
            let playlistName = document.name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? String(localized: "Imported Playlist")

            var missingSongs: [PlaylistTransferDocument.SongReference] = []
            let importedEntries = document.songs.compactMap { song -> PlaylistEntry? in
                guard let track = environment.libraryDatabase.trackOrNil(byID: song.trackID) else {
                    missingSongs.append(song)
                    return nil
                }
                return track.playlistEntry
            }

            presentImportDestinationChoice(
                playlistName: playlistName,
                coverImageData: document.coverImageData,
                entries: importedEntries,
                missingSongs: missingSongs,
                done: done,
            )
        } catch {
            AppLog.error(self, "handleImportedFile failed url=\(fileName) error=\(error)")
            presentAlert(
                title: String(localized: "Import Failed"),
                message: String(localized: "The selected file is not a valid playlist export."),
                onDismiss: done,
            )
        }
    }

    func share(
        playlist: Playlist,
        barButtonItem: UIBarButtonItem? = nil,
        sourceView: UIView? = nil,
        sourceRect: CGRect? = nil,
    ) {
        guard let viewController else { return }

        do {
            let fileURL = try makeExportFile(for: playlist)
            ActivitySheetPresenter.present(
                on: viewController,
                items: [fileURL],
                barButtonItem: barButtonItem,
                sourceView: sourceView,
                sourceRect: sourceRect,
            ) { _, _, _, _ in
                self.cleanupExportDirectory(fileURL.deletingLastPathComponent())
            }
        } catch {
            AppLog.error(self, "share failed playlistID=\(playlist.id) error=\(error)")
            presentAlert(
                title: String(localized: "Playlist Sharing Failed"),
                message: error.localizedDescription,
            )
        }
    }
}

extension PlaylistTransferCoordinator: UIDocumentPickerDelegate {
    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        handleImportedFile(url)
    }
}

private extension PlaylistTransferCoordinator {
    func presentImportDestinationChoice(
        playlistName: String,
        coverImageData: Data?,
        entries: [PlaylistEntry],
        missingSongs: [PlaylistTransferDocument.SongReference],
        done: @escaping @MainActor () -> Void,
    ) {
        guard let viewController else {
            done()
            return
        }

        playlistStore.reload()
        guard !playlistStore.playlists.isEmpty, !entries.isEmpty else {
            importAsNewPlaylist(
                playlistName: playlistName,
                coverImageData: coverImageData,
                entries: entries,
                missingSongs: missingSongs,
                done: done,
            )
            return
        }

        let alert = UIAlertController(
            title: String(localized: "Import Playlist"),
            message: String(localized: "Import \"\(playlistName)\" with \(entries.count) songs as a new playlist, or merge the songs into an existing playlist."),
            preferredStyle: .alert,
        )
        alert.addAction(title: String(localized: "Cancel"), style: .cancel, handler: done)
        alert.addAction(title: String(localized: "Merge into Existing…")) { [weak self] in
            guard let self else { return done() }
            presentMergeTargetPicker(entries: entries, missingSongs: missingSongs, done: done)
        }
        alert.addAction(title: String(localized: "Import as New"), isPreferred: true) { [weak self] in
            guard let self else { return done() }
            importAsNewPlaylist(
                playlistName: playlistName,
                coverImageData: coverImageData,
                entries: entries,
                missingSongs: missingSongs,
                done: done,
            )
        }
        present(alert, on: viewController, done: done)
    }

    /// Presents `controller` over whatever shows; `done` runs at once if
    /// it could not be presented, so later imports are not held up.
    func present(_ controller: UIViewController, on viewController: UIViewController, done: @escaping @MainActor () -> Void) {
        viewController.presentOnTop(controller, animated: true)
        DispatchQueue.main.async {
            guard controller.presentingViewController == nil, !controller.isBeingPresented else { return }
            AppLog.warning("PlaylistTransferCoordinator", "import step not shown: \(type(of: controller))")
            done()
        }
    }

    func importAsNewPlaylist(
        playlistName: String,
        coverImageData: Data?,
        entries: [PlaylistEntry],
        missingSongs: [PlaylistTransferDocument.SongReference],
        done: @escaping @MainActor () -> Void,
    ) {
        let playlist = playlistStore.importPlaylist(
            name: playlistName,
            coverImageData: coverImageData,
            entries: entries,
        )
        onImportCompleted(playlist)
        var lines = [String(localized: "Imported \"\(playlist.name)\" with \(entries.count) songs.")]
        appendMissingSongs(missingSongs, to: &lines)
        presentAlert(title: String(localized: "Playlist Imported"), message: lines.joined(separator: "\n"), onDismiss: done)
    }

    func presentMergeTargetPicker(
        entries: [PlaylistEntry],
        missingSongs: [PlaylistTransferDocument.SongReference],
        done: @escaping @MainActor () -> Void,
    ) {
        guard let viewController else {
            done()
            return
        }
        let picker = PlaylistPickerViewController(
            title: String(localized: "Merge into Playlist"),
            playlists: playlistStore.playlists,
        ) { [weak self] target in
            guard let self, let target else { return done() }
            merge(entries: entries, into: target, missingSongs: missingSongs, done: done)
        }
        let navigationController = UINavigationController(rootViewController: picker)
        navigationController.modalPresentationStyle = .formSheet
        // A swipe down closes the sheet as Cancel does.
        navigationController.presentationController?.delegate = picker
        present(navigationController, on: viewController, done: done)
    }

    func merge(
        entries: [PlaylistEntry],
        into target: Playlist,
        missingSongs: [PlaylistTransferDocument.SongReference],
        done: @escaping @MainActor () -> Void,
    ) {
        let result = playlistStore.mergeSongsSkippingDuplicates(entries, into: target.id)
        guard let updated = playlistStore.playlist(for: target.id) else { return done() }
        onImportCompleted(updated)

        var lines = [String(localized: "Merged \(result.added) songs into \"\(updated.name)\".")]
        if result.skippedDuplicates > 0 {
            lines.append(String(localized: "Skipped \(result.skippedDuplicates) songs already in the playlist."))
        }
        appendMissingSongs(missingSongs, to: &lines)
        presentAlert(title: String(localized: "Playlist Merged"), message: lines.joined(separator: "\n"), onDismiss: done)
    }

    func appendMissingSongs(_ missingSongs: [PlaylistTransferDocument.SongReference], to lines: inout [String]) {
        guard !missingSongs.isEmpty else { return }
        lines.append("")
        lines.append(String(localized: "Missing \(missingSongs.count) songs in this library:"))
        let previewSongs = Array(missingSongs.prefix(8))
        lines.append(contentsOf: previewSongs.map { "- \($0.title) - \($0.artistName)" })
        let remainingCount = missingSongs.count - previewSongs.count
        if remainingCount > 0 {
            lines.append(String(localized: "... and \(remainingCount) more"))
        }
    }

    func makeExportFile(for playlist: Playlist) throws -> URL {
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("am-playlist-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let document = PlaylistTransferDocument(playlist: playlist)
        let fileURL = directoryURL.appendingPathComponent(document.exportFileName)
        try document.encoded().write(to: fileURL)
        return fileURL
    }

    func cleanupExportDirectory(_ directoryURL: URL) {
        do {
            try FileManager.default.removeItem(at: directoryURL)
        } catch {
            AppLog.error(self, "cleanupExportDirectory failed url=\(directoryURL.lastPathComponent) error=\(error)")
        }
    }

    func presentAlert(title: String, message: String, onDismiss: @escaping @MainActor () -> Void = {}) {
        guard let viewController else {
            onDismiss()
            return
        }
        let alert = ConfirmationAlertPresenter.makeNotice(title: title, message: message, onDismiss: onDismiss)
        present(alert, on: viewController, done: onDismiss)
    }
}

@MainActor
private final class PlaylistPickerViewController: UIViewController, UITableViewDelegate, UIAdaptivePresentationControllerDelegate {
    private let playlists: [Playlist]
    /// The playlist picked, or nil when the sheet closed without one;
    /// called once.
    private var onPick: ((Playlist?) -> Void)?
    private let tableView = UITableView(frame: UIScreen.main.bounds, style: .insetGrouped)
    private lazy var dataSource = UITableViewDiffableDataSource<Int, UUID>(tableView: tableView) { [weak self] tableView, indexPath, playlistID in
        let cell = tableView.dequeueReusableCell(withIdentifier: PlaylistPickerCell.reuseID, for: indexPath)
        if let pickerCell = cell as? PlaylistPickerCell,
           let playlist = self?.playlists.first(where: { $0.id == playlistID })
        {
            pickerCell.configure(name: playlist.name, songCount: playlist.songs.count)
        }
        return cell
    }

    init(title: String, playlists: [Playlist], onPick: @escaping (Playlist?) -> Void) {
        self.playlists = playlists
        self.onPick = onPick
        super.init(nibName: nil, bundle: nil)
        self.title = title
        preferredContentSize = CGSize(width: 500, height: 500 - 44)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in
                let onPick = self?.onPick
                self?.onPick = nil
                self?.dismiss(animated: true) { onPick?(nil) }
            },
        )

        tableView.delegate = self
        tableView.register(PlaylistPickerCell.self, forCellReuseIdentifier: PlaylistPickerCell.reuseID)
        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.backgroundColor = .clear
        tableView.applySoftEdgeEffects()
        view.addSubview(tableView)

        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems(playlists.map(\.id), toSection: 0)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard let playlistID = dataSource.itemIdentifier(for: indexPath),
              let playlist = playlists.first(where: { $0.id == playlistID })
        else { return }
        let onPick = onPick
        self.onPick = nil
        dismiss(animated: true) { onPick?(playlist) }
    }

    func presentationControllerDidDismiss(_: UIPresentationController) {
        let onPick = onPick
        self.onPick = nil
        onPick?(nil)
    }
}

private final class PlaylistPickerCell: TableBaseCell {
    func configure(name: String, songCount: Int) {
        var content = defaultContentConfiguration()
        content.text = name
        content.secondaryText = LibrarySummaryText.songCount(songCount)
        content.image = UIImage(systemName: "music.note.list")
        contentConfiguration = content
    }
}
