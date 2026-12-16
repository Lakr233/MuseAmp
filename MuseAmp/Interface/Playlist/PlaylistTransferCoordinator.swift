import AlertController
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

    func handleImportedFile(_ url: URL) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let document = try decoder.decode(PlaylistTransferDocument.self, from: Data(contentsOf: url))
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
            )
        } catch {
            AppLog.error(self, "handleImportedFile failed url=\(url.lastPathComponent) error=\(error)")
            presentAlert(
                title: String(localized: "Import Failed"),
                message: String(localized: "The selected file is not a valid playlist export."),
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
    ) {
        guard let viewController else { return }

        playlistStore.reload()
        guard !playlistStore.playlists.isEmpty, !entries.isEmpty else {
            importAsNewPlaylist(
                playlistName: playlistName,
                coverImageData: coverImageData,
                entries: entries,
                missingSongs: missingSongs,
            )
            return
        }

        let alert = AlertViewController(
            title: "Import Playlist",
            message: "Import \"\(playlistName)\" with \(entries.count) songs as a new playlist, or merge the songs into an existing playlist.",
        ) { [weak self] context in
            context.addAction(title: "Cancel") { context.dispose() }
            context.addAction(title: "Merge into Existing…") {
                context.dispose {
                    self?.presentMergeTargetPicker(entries: entries, missingSongs: missingSongs)
                }
            }
            context.addAction(title: "Import as New", attribute: .accent) {
                context.dispose {
                    self?.importAsNewPlaylist(
                        playlistName: playlistName,
                        coverImageData: coverImageData,
                        entries: entries,
                        missingSongs: missingSongs,
                    )
                }
            }
        }
        viewController.presentOnTop(alert, animated: true)
    }

    func importAsNewPlaylist(
        playlistName: String,
        coverImageData: Data?,
        entries: [PlaylistEntry],
        missingSongs: [PlaylistTransferDocument.SongReference],
    ) {
        let playlist = playlistStore.importPlaylist(
            name: playlistName,
            coverImageData: coverImageData,
            entries: entries,
        )
        onImportCompleted(playlist)
        var lines = [String(localized: "Imported \"\(playlist.name)\" with \(entries.count) songs.")]
        appendMissingSongs(missingSongs, to: &lines)
        presentAlert(title: String(localized: "Playlist Imported"), message: lines.joined(separator: "\n"))
    }

    func presentMergeTargetPicker(
        entries: [PlaylistEntry],
        missingSongs: [PlaylistTransferDocument.SongReference],
    ) {
        guard let viewController else { return }
        let picker = PlaylistPickerViewController(
            title: String(localized: "Merge into Playlist"),
            playlists: playlistStore.playlists,
        ) { [weak self] target in
            self?.merge(entries: entries, into: target, missingSongs: missingSongs)
        }
        let navigationController = UINavigationController(rootViewController: picker)
        navigationController.modalPresentationStyle = .formSheet
        viewController.presentOnTop(navigationController, animated: true)
    }

    func merge(
        entries: [PlaylistEntry],
        into target: Playlist,
        missingSongs: [PlaylistTransferDocument.SongReference],
    ) {
        let result = playlistStore.mergeSongsSkippingDuplicates(entries, into: target.id)
        guard let updated = playlistStore.playlist(for: target.id) else { return }
        onImportCompleted(updated)

        var lines = [String(localized: "Merged \(result.added) songs into \"\(updated.name)\".")]
        if result.skippedDuplicates > 0 {
            lines.append(String(localized: "Skipped \(result.skippedDuplicates) songs already in the playlist."))
        }
        appendMissingSongs(missingSongs, to: &lines)
        presentAlert(title: String(localized: "Playlist Merged"), message: lines.joined(separator: "\n"))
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(document).write(to: fileURL)
        return fileURL
    }

    func cleanupExportDirectory(_ directoryURL: URL) {
        do {
            try FileManager.default.removeItem(at: directoryURL)
        } catch {
            AppLog.error(self, "cleanupExportDirectory failed url=\(directoryURL.lastPathComponent) error=\(error)")
        }
    }

    func presentAlert(title: String, message: String) {
        guard let viewController else { return }
        ConfirmationAlertPresenter.presentNotice(on: viewController, title: title, message: message)
    }
}

@MainActor
private final class PlaylistPickerViewController: UIViewController, UITableViewDelegate {
    private let playlists: [Playlist]
    private let onPick: (Playlist) -> Void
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

    init(title: String, playlists: [Playlist], onPick: @escaping (Playlist) -> Void) {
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
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) },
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
        dismiss(animated: true) { onPick(playlist) }
    }
}

private final class PlaylistPickerCell: TableBaseCell {
    func configure(name: String, songCount: Int) {
        var content = defaultContentConfiguration()
        content.text = name
        content.secondaryText = String(localized: "\(songCount) songs")
        content.image = UIImage(systemName: "music.note.list")
        contentConfiguration = content
    }
}
