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
final class PlaylistDetailViewController: MediaDetailViewController, UITableViewDelegate, UITableViewDragDelegate {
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
    var headerArtworkImage: UIImage?

    lazy var menus = MediaMenuDependencies(environment: environment, viewController: self)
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

        updateOptionsMenu()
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
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshDownloadStateUI()
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        tableView.setEditing(editing, animated: animated)
    }

    @objc private func handleLibraryDidSync() {
        refreshDownloadStateUI()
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
        updateOptionsMenu()
    }

    // MARK: - Header

    func populateHeader() {
        guard let playlist else {
            headerArtworkImage = nil
            reloadHeaderCell()
            return
        }
        title = playlist.name
        headerCoverTask?.cancel()

        if let coverData = playlist.coverImageData, let image = UIImage(data: coverData) {
            AppLog.verbose(self, "populateHeader playlistID=\(playlist.id) using custom cover bytes=\(coverData.count)")
            headerArtworkImage = image
            reloadHeaderCell()
            return
        }

        guard !playlist.songs.isEmpty else {
            AppLog.verbose(self, "populateHeader playlistID=\(playlist.id) no songs reset artwork")
            headerArtworkImage = nil
            reloadHeaderCell()
            return
        }

        AppLog.verbose(self, "populateHeader playlistID=\(playlist.id) generating artwork")
        loadGeneratedHeaderCover(for: playlist, invalidateCache: false)
    }

    func loadGeneratedHeaderCover(for playlist: Playlist, invalidateCache: Bool) {
        headerCoverTask?.cancel()
        headerArtworkImage = nil
        reloadHeaderCell()

        headerCoverTask = Task { @MainActor [weak self, playlist] in
            guard let self else { return }
            if invalidateCache {
                await environment.playlistCoverArtworkCache.invalidateCache(for: playlist)
            }
            let image = await generatedCoverImage(for: playlist, sideLength: 200, shuffled: invalidateCache)
            guard !Task.isCancelled, playlistID == playlist.id else { return }
            headerArtworkImage = image
            reloadHeaderCell()
            if invalidateCache {
                AppLog.info(self, "regenerateCover completed playlistID=\(playlist.id)")
            } else {
                AppLog.verbose(self, "header cover task applied playlistID=\(playlist.id)")
            }
        }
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
        tableView.dragInteractionEnabled = true
        tableView.dragDelegate = self

        configureDetailTableView(backgroundColor: .systemBackground)
    }

    private func footerText() -> String? {
        guard let playlist, !playlist.songs.isEmpty else { return nil }
        let songCount = playlist.songs.count
        let totalMillis = playlist.songs.compactMap(\.durationMillis).reduce(0, +)
        let songCountText = songCount == 1 ? String(localized: "1 song") : String(localized: "\(songCount) songs")
        guard totalMillis > 0 else { return songCountText }
        return String(localized: "\(songCountText), \(totalMillis / 1000 / 60) minutes")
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

        dataSource.apply(snapshot, animatingDifferences: false)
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

    init(
        tableView: UITableView,
        playlistID: UUID,
        store: PlaylistStore,
        onDeleteSong: @escaping (PlaylistEntry) -> Void,
        cellProvider: @escaping UITableViewDiffableDataSource<PlaylistDetailSection, PlaylistDetailItem>.CellProvider,
    ) {
        self.playlistID = playlistID
        self.store = store
        self.onDeleteSong = onDeleteSong
        super.init(tableView: tableView, cellProvider: cellProvider)
    }

    override func tableView(_: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        isSongItem(at: indexPath)
    }

    override func tableView(_: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        isSongItem(at: indexPath)
    }

    override func tableView(_: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        guard let sourceItem = itemIdentifier(for: sourceIndexPath),
              case let .song(entryID, _) = sourceItem
        else { return }
        let tracksSnapshot = snapshot().itemIdentifiers(inSection: .tracks)
        guard let sourceTrackIndex = tracksSnapshot.firstIndex(of: sourceItem) else { return }

        let destTrackIndex = itemIdentifier(for: destinationIndexPath).flatMap { tracksSnapshot.firstIndex(of: $0) }
            ?? max(tracksSnapshot.count - 1, 0)
        AppLog.info("PlaylistDetailViewController", "moveSong from=\(sourceTrackIndex) to=\(destTrackIndex) playlistID=\(playlistID)")
        // By entry ID: a stale row index can never move the wrong song.
        store.moveSong(entryID: entryID, in: playlistID, to: destTrackIndex)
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
