//
//  PlaylistDetailViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import MuseAmpDatabaseKit
import SnapKit
import UIKit

nonisolated enum PlaylistDetailSection: Int, Hashable {
    case header
    case tracks
    case footer
}

nonisolated enum PlaylistDetailItem: Hashable {
    case header
    case song(entryID: String, trackID: String)
    case footer
}

@MainActor
final class PlaylistDetailViewController: MediaDetailViewController, UITableViewDelegate {
    private static let headerCoverSideLength: CGFloat = 200

    let playlistID: UUID
    let environment: AppEnvironment

    private var cancellables: Set<AnyCancellable> = []

    var store: PlaylistStore {
        environment.playlistStore
    }

    var playlist: Playlist? {
        store.playlist(for: playlistID)
    }

    var dataSource: PlaylistDetailDiffableDataSource!
    var headerCoverTask: Task<Void, Never>?
    var localArtworkPrefetchTask: Task<Void, Never>?
    private(set) var headerArtworkImage: UIImage?
    private var headerCoverData: Data?
    private var isHoldingSnapshot = false

    lazy var menus = MenuHost(environment: environment, viewController: self, place: MenuPlace(.playlist(id: playlistID)))
    lazy var playlistTransferCoordinator = PlaylistTransferCoordinator(viewController: self, environment: environment)
    lazy var coverPreviewPresenter = ImageQuickLookPreviewPresenter(viewController: self)

    // MARK: - Init

    init(playlistID: UUID, environment: AppEnvironment) {
        self.playlistID = playlistID
        self.environment = environment
        super.init(tableStyle: .plain)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "playlist.detail"
        title = playlist?.name ?? String(localized: "Playlist")

        configureOptionsMenu()
        configureTableView()
        configureDataSource()
        populateHeader()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePlaylistStoreDidChange),
            name: .playlistsDidChange,
            object: store,
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLibraryDidSync),
            name: .libraryDidSync,
            object: nil,
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleArtworkDidUpdate(_:)),
            name: .artworkDidUpdate,
            object: nil,
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePlaylistArtworkDidUpdate(_:)),
            name: .playlistArtworkDidUpdate,
            object: store,
        )

        LibraryUI.observeCleanSongTitle(in: &cancellables) { [weak self] in
            LibraryUI.reconfigureAllItems(in: self?.dataSource)
        }

        observeDetailPlaybackTrackChange(
            playbackController: environment.playbackController,
            in: &cancellables,
        ) { [weak self] in
            self?.reconfigureSongCells()
        }
    }

    @MainActor deinit {
        headerCoverTask?.cancel()
        localArtworkPrefetchTask?.cancel()
        NotificationCenter.default.removeObserver(self, name: .playlistsDidChange, object: store)
        NotificationCenter.default.removeObserver(self, name: .libraryDidSync, object: nil)
        NotificationCenter.default.removeObserver(self, name: .artworkDidUpdate, object: nil)
        NotificationCenter.default.removeObserver(self, name: .playlistArtworkDidUpdate, object: store)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshDownloadStateUI()
    }

    // A menu open when the screen goes or changes size may never report its
    // end: held updates go through now (L4).
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        menus.releaseContextMenuHold()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        menus.releaseContextMenuHold()
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        tableView.setEditing(editing, animated: animated)
    }

    @objc private func handleLibraryDidSync() {
        refreshDownloadStateUI()
    }

    @objc private func handleArtworkDidUpdate(_ notification: Notification) {
        let trackIDs = notification.userInfo?[AppNotificationUserInfoKey.trackIDs] as? [String] ?? []
        guard !trackIDs.isEmpty else { return }
        reconfigureSongCells(matchingTrackIDs: Set(trackIDs))
    }

    @objc private func handlePlaylistArtworkDidUpdate(_ notification: Notification) {
        let playlistIDs = notification.userInfo?[AppNotificationUserInfoKey.playlistIDs] as? [UUID] ?? []
        guard playlistIDs.contains(playlistID) else { return }
        populateHeader()
    }

    @objc private func handlePlaylistStoreDidChange() {
        guard store.playlist(for: playlistID) != nil else {
            if navigationController?.topViewController === self {
                navigationController?.popViewController(animated: true)
            }
            return
        }
        refreshDownloadStateUI()
    }

    func refreshDownloadStateUI() {
        store.reload()
        populateHeader()
        applySnapshot()
        prefetchLocalArtworkIfNeeded()
    }

    // MARK: - Header

    func populateHeader() {
        guard let playlist else {
            setHeaderArtwork(nil)
            return
        }
        title = playlist.name
        headerCoverTask?.cancel()

        if let coverData = playlist.coverImageData,
           let image = coverData == headerCoverData ? headerArtworkImage : UIImage(data: coverData)
        {
            headerCoverData = coverData
            setHeaderArtwork(image)
            return
        }
        headerCoverData = nil

        guard !playlist.songs.isEmpty else {
            AppLog.verbose(self, "populateHeader playlistID=\(playlist.id) no songs reset artwork")
            setHeaderArtwork(nil)
            return
        }

        loadGeneratedHeaderCover(for: playlist, invalidateCache: false)
    }

    /// The cover on screen stays until the new one is ready.
    func loadGeneratedHeaderCover(for playlist: Playlist, invalidateCache: Bool) {
        headerCoverTask?.cancel()
        if headerArtworkImage == nil {
            setHeaderArtwork(environment.playlistCoverArtworkCache.latestImage(
                for: playlist,
                sideLength: Self.headerCoverSideLength,
                scale: UIScreen.main.scale,
            ))
        }

        headerCoverTask = Task { @MainActor [weak self, playlist] in
            guard let self else { return }
            if invalidateCache {
                await environment.playlistCoverArtworkCache.invalidateCache(for: playlist)
            }
            let image = await generatedCoverImage(
                for: playlist,
                sideLength: Self.headerCoverSideLength,
                shuffled: invalidateCache,
            )
            guard !Task.isCancelled else { return }
            setHeaderArtwork(image)
            if invalidateCache {
                AppLog.info(self, "regenerateCover completed playlistID=\(playlist.id)")
            }
        }
    }

    private func setHeaderArtwork(_ image: UIImage?) {
        guard image !== headerArtworkImage else { return }
        headerArtworkImage = image
        reloadHeaderCell()
    }

    func reloadHeaderCell() {
        guard let dataSource else { return }
        var snapshot = dataSource.snapshot()
        guard snapshot.indexOfSection(.header) != nil else { return }
        snapshot.reconfigureItems([.header])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // MARK: - Table View

    private func configureTableView() {
        tableView.delegate = self
        tableView.register(PlaylistHeaderCell.self, forCellReuseIdentifier: PlaylistHeaderCell.reuseID)
        tableView.register(AmSongCell.self, forCellReuseIdentifier: AmSongCell.reuseID)
        tableView.register(DetailFooterCell.self, forCellReuseIdentifier: DetailFooterCell.reuseID)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.sectionHeaderTopPadding = 0
        configureDragAndDrop()

        configureDetailTableView(backgroundColor: .systemBackground)
    }

    private func footerText() -> String? {
        guard let playlist, !playlist.songs.isEmpty else { return nil }
        return LibrarySummaryText.songsAndDuration(of: playlist.songs)
    }

    // MARK: - Diffable Data Source

    private func configureDataSource() {
        dataSource = PlaylistDetailDiffableDataSource(
            tableView: tableView,
            playlistID: playlistID,
            store: store,
            onDeleteSong: { [weak self] song in
                self?.removeSongFromPlaylist(song)
            },
            onMoveSong: { [weak self] entryID, source, destination in
                guard let self else { return }
                menus.moveRow(entryID, in: playlistID, from: source, to: destination)
            },
        ) { [weak self] tableView, indexPath, item -> UITableViewCell? in
            guard let self else { return UITableViewCell() }

            switch item {
            case .header:
                guard let cell = tableView.dequeueReusableCell(
                    withIdentifier: PlaylistHeaderCell.reuseID, for: indexPath,
                ) as? PlaylistHeaderCell else {
                    return UITableViewCell()
                }
                if let image = headerArtworkImage {
                    cell.artworkImageView.setImage(image)
                } else {
                    cell.artworkImageView.reset()
                }
                return cell

            case let .song(entryID, trackID):
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: AmSongCell.reuseID,
                    for: indexPath,
                ) as! AmSongCell
                guard let song = playlist?.songs.first(where: { $0.entryID == entryID }) else { return cell }
                cell.configure(content: SongRowContent(playlistEntry: song, artworkURL: artworkURL(for: song)))
                cell.setDownloadedIndicatorVisible(environment.downloadStore.isDownloaded(trackID: song.trackID))
                cell.setNowPlaying(trackID == environment.playbackController.latestSnapshot.currentTrack?.id)
                menus.applyAccessibilityActions(to: cell, for: .song(SongRef(song)), playContext: playlistSongs)
                return cell

            case .footer:
                guard let cell = tableView.dequeueReusableCell(
                    withIdentifier: DetailFooterCell.reuseID, for: indexPath,
                ) as? DetailFooterCell else {
                    return UITableViewCell()
                }
                cell.configure(text: footerText())
                cell.isUserInteractionEnabled = false
                return cell
            }
        }

        dataSource.defaultRowAnimation = .fade
        applySnapshot()
    }

    func reconfigureSongCells(matchingTrackIDs trackIDs: Set<String>? = nil) {
        guard let dataSource else { return }
        var snapshot = dataSource.snapshot()
        let songItems = snapshot.itemIdentifiers(inSection: .tracks).filter { item in
            guard case let .song(_, trackID) = item else { return false }
            return trackIDs?.contains(trackID) ?? true
        }
        guard !songItems.isEmpty else { return }
        snapshot.reconfigureItems(songItems)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func applySnapshot() {
        // The rows stay put under an open long-press menu; the newest list
        // applies once it has gone (plan §8.1).
        guard !menus.isShowingContextMenu else {
            if !isHoldingSnapshot {
                isHoldingSnapshot = true
                menus.afterContextMenuCloses { [weak self] in
                    self?.isHoldingSnapshot = false
                    self?.applySnapshot()
                }
            }
            let songs = playlist?.songs ?? []
            menus.dismissContextMenu(in: tableView) { entryID in songs.contains { $0.entryID == entryID } }
            return
        }
        let current = dataSource.snapshot()
        let snapshot = makeSnapshot(replacing: current)

        // A removed song fades out. Every other change, such as a reorder the
        // table view has already shown, applies in place.
        let songItems = snapshot.itemIdentifiers(inSection: .tracks)
        let remainingItems = Set(songItems)
        let keptItems = current.indexOfSection(.tracks) == nil
            ? []
            : current.itemIdentifiers(inSection: .tracks).filter(remainingItems.contains)
        let onlyRemovesSongs = keptItems == songItems && current.numberOfItems > snapshot.numberOfItems
        dataSource.apply(snapshot, animatingDifferences: onlyRemovesSongs && viewIfLoaded?.window != nil)
    }

    /// Rows that stay are configured again: their entry IDs do not tell
    /// whether a song's details or the song count changed.
    func makeSnapshot(
        replacing current: NSDiffableDataSourceSnapshot<PlaylistDetailSection, PlaylistDetailItem>,
    ) -> NSDiffableDataSourceSnapshot<PlaylistDetailSection, PlaylistDetailItem> {
        var snapshot = NSDiffableDataSourceSnapshot<PlaylistDetailSection, PlaylistDetailItem>()
        snapshot.appendSections([.header])
        snapshot.appendItems([.header], toSection: .header)
        snapshot.appendSections([.tracks])
        if let songs = playlist?.songs {
            snapshot.appendItems(songs.map { .song(entryID: $0.entryID, trackID: $0.trackID) }, toSection: .tracks)
        }
        if footerText() != nil {
            snapshot.appendSections([.footer])
            snapshot.appendItems([.footer], toSection: .footer)
        }

        let currentItems = Set(current.itemIdentifiers)
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { $0 != .header && currentItems.contains($0) })
        return snapshot
    }
}

// MARK: - UIImagePickerControllerDelegate

extension PlaylistDetailViewController: UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any],
    ) {
        picker.dismiss(animated: true)
        guard let image = (info[.editedImage] as? UIImage) ?? (info[.originalImage] as? UIImage) else { return }

        let maxSize: CGFloat = 600
        let scale = min(maxSize / image.size.width, maxSize / image.size.height, 1)
        let newSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: newSize).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }

        store.updateCover(id: playlistID, imageData: resized.jpegData(compressionQuality: 0.8))
        populateHeader()
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }
}

// MARK: - Supporting Types

@MainActor
final class PlaylistDetailDiffableDataSource: UITableViewDiffableDataSource<PlaylistDetailSection, PlaylistDetailItem> {
    private let playlistID: UUID
    private let store: PlaylistStore
    private let onDeleteSong: (PlaylistEntry) -> Void
    /// A song row the table moved: its entry ID, and where it was and is
    /// among the songs. The page hands it to its menu host.
    private let onMoveSong: (_ entryID: String, _ source: Int, _ destination: Int) -> Void

    init(
        tableView: UITableView,
        playlistID: UUID,
        store: PlaylistStore,
        onDeleteSong: @escaping (PlaylistEntry) -> Void,
        onMoveSong: @escaping (_ entryID: String, _ source: Int, _ destination: Int) -> Void,
        cellProvider: @escaping UITableViewDiffableDataSource<PlaylistDetailSection, PlaylistDetailItem>.CellProvider,
    ) {
        self.playlistID = playlistID
        self.store = store
        self.onDeleteSong = onDeleteSong
        self.onMoveSong = onMoveSong
        super.init(tableView: tableView, cellProvider: cellProvider)
    }

    override func tableView(_: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        isSongItem(at: indexPath)
    }

    override func tableView(_: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        isSongItem(at: indexPath)
    }

    /// A drag of one song row within the page, or a move in Reorder mode.
    /// The move goes to the menu host, as a drop of several rows does.
    override func tableView(_: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        guard let sourceItem = itemIdentifier(for: sourceIndexPath),
              case let .song(entryID, _) = sourceItem
        else { return }
        let tracksSnapshot = snapshot().itemIdentifiers(inSection: .tracks)
        guard let sourceTrackIndex = tracksSnapshot.firstIndex(of: sourceItem) else { return }

        let destTrackIndex = itemIdentifier(for: destinationIndexPath).flatMap { tracksSnapshot.firstIndex(of: $0) }
            ?? max(tracksSnapshot.count - 1, 0)
        // By entry ID: a stale row index can never move the wrong song.
        onMoveSong(entryID, sourceTrackIndex, destTrackIndex)
    }

    override func tableView(
        _: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath,
    ) {
        guard editingStyle == .delete,
              let item = itemIdentifier(for: indexPath),
              case let .song(entryID, _) = item,
              let song = store.playlist(for: playlistID)?.songs.first(where: { $0.entryID == entryID })
        else { return }
        onDeleteSong(song)
    }

    private func isSongItem(at indexPath: IndexPath) -> Bool {
        guard let item = itemIdentifier(for: indexPath), case .song = item else { return false }
        return true
    }
}

@MainActor
private final class PlaylistHeaderCell: TableBaseCell {
    let artworkImageView = MuseAmpImageView()

    private let shadowContainer: UIView = {
        let view = UIView()
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.25
        view.layer.shadowRadius = 10
        view.layer.shadowOffset = CGSize(width: 0, height: 5)
        return view
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        artworkImageView.configure(placeholder: "music.note.list", cornerRadius: 12)
        shadowContainer.addSubview(artworkImageView)
        contentView.addSubview(shadowContainer)

        artworkImageView.snp.makeConstraints { $0.edges.equalToSuperview() }
        shadowContainer.snp.makeConstraints { make in
            make.size.equalTo(200)
            make.top.bottom.equalToSuperview().inset(InterfaceStyle.Spacing.medium)
            make.centerX.equalToSuperview()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkImageView.reset()
    }
}
