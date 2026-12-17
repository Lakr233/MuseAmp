//
//  ArtistDetailViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import MuseAmpDatabaseKit
import UIKit

nonisolated enum ArtistSection: Hashable {
    case header
    case albums
    case appearsOn
    case songs
    /// Placeholders or a message while there is nothing to show.
    case status
}

nonisolated enum ArtistItem: Hashable {
    case header
    case title(ArtistSection)
    case shelf(ArtistSection)
    case song(id: String)
    case skeleton(index: Int)
    case message
}

/// The artist page (UI 4): the artist's albums and the albums it appears
/// on as cover shelves, then its songs. Its data comes from
/// `ArtistPageModel`, so an artist known on the device opens at once and
/// without a network; server albums merge in when they arrive.
@MainActor
final class ArtistDetailViewController: CatalogPageViewController {
    let reference: ArtistReference
    let environment: AppEnvironment
    let model: ArtistPageModel
    var dataSource: UITableViewDiffableDataSource<ArtistSection, ArtistItem>!
    lazy var menus = MenuHost(environment: environment, viewController: self, place: MenuPlace(.artist(key: reference.key)))

    private(set) var artist: ResolvedArtist
    private(set) var songsByID: [String: LibrarySongRow] = [:]
    /// The artist's whole library queue (newest album first), for Play,
    /// Shuffle and the menus. Read off the main thread when the songs
    /// change.
    var playbackRows: [LibrarySongRow] = []
    private var playbackRowsToken = 0
    private var shownHeader: MediaHeaderContent?
    private var hasAppliedInitialData = false
    private var cancellables: Set<AnyCancellable> = []

    init(reference: ArtistReference, environment: AppEnvironment) {
        self.reference = reference
        self.environment = environment
        model = ArtistPageModel(
            reference: reference,
            resolver: environment.libraryResolver,
            monitor: environment.serverAvailability,
        )
        artist = model.state.artist
        super.init(pageModel: model, heldCellTypes: [AmSongCell.self, AlbumShelfCell.self], tableStyle: .plain)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "detail.artist"
        title = artist.displayName
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: buildNavigationMenu(),
        )

        configureTableView()
        configureDataSource()

        model.onStateChange = { [weak self] state in
            self?.apply(state)
        }
        model.onUpdateEnded = { [weak self] in
            self?.pullToRefresh.endRefreshing()
        }
        menus.playbackSourceProvider = { [weak self] in
            self?.playbackSource ?? .library
        }
        apply(model.state)
        model.start()
        LibraryUI.observeCleanSongTitle(in: &cancellables) { [weak self] in
            self?.reconfigureSongCells()
        }
        observeDetailPlaybackTrackChange(
            playbackController: environment.playbackController,
            in: &cancellables,
        ) { [weak self] in
            self?.reconfigureSongCells()
        }
    }

    override func libraryDidSync() {
        refreshPlaybackRows()
    }

    // MARK: - State

    private func apply(_ state: ArtistPageModel.State) {
        let previous = artist
        artist = state.artist
        songsByID = Dictionary(state.artist.songs.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        title = artist.displayName
        navigationItem.rightBarButtonItem?.menu = buildNavigationMenu()
        // While a server could know the artist.
        updatePullToRefresh(
            canRefresh: state.artist.kind == .artist
                && !state.artist.reference.key.isEmpty
                && state.artist.availability != .notConfigured,
        )
        if previous.songCount != artist.songCount || previous.isInLibrary != artist.isInLibrary || playbackRowsToken == 0 {
            refreshPlaybackRows()
        }

        guard dataSource != nil else {
            return
        }
        var changed: [ArtistItem] = []
        if headerContent() != shownHeader {
            changed.append(.header)
        }
        if previous.ownAlbums != artist.ownAlbums {
            changed.append(contentsOf: [.shelf(.albums), .title(.albums)])
        }
        if previous.appearsOn != artist.appearsOn {
            changed.append(contentsOf: [.shelf(.appearsOn), .title(.appearsOn)])
        }
        if previous.songs != artist.songs || previous.songCount != artist.songCount {
            changed.append(.title(.songs))
            changed.append(contentsOf: artist.songs.map { ArtistItem.song(id: $0.trackID) })
        }
        applySnapshot(state: state, reconfiguring: changed)
    }

    func albums(for section: ArtistSection) -> [ResolvedArtistAlbum] {
        section == .appearsOn ? artist.appearsOn : artist.ownAlbums
    }

    private func applySnapshot(state: ArtistPageModel.State, reconfiguring changedItems: [ArtistItem]) {
        var snapshot = NSDiffableDataSourceSnapshot<ArtistSection, ArtistItem>()
        snapshot.appendSections([.header])
        snapshot.appendItems([.header], toSection: .header)

        switch state.content {
        case .tracks, .empty:
            if !artist.ownAlbums.isEmpty {
                snapshot.appendSections([.albums])
                snapshot.appendItems([.title(.albums), .shelf(.albums)], toSection: .albums)
            }
            if !artist.appearsOn.isEmpty {
                snapshot.appendSections([.appearsOn])
                snapshot.appendItems([.title(.appearsOn), .shelf(.appearsOn)], toSection: .appearsOn)
            }
            if !artist.songs.isEmpty {
                snapshot.appendSections([.songs])
                snapshot.appendItems([.title(.songs)], toSection: .songs)
                var seen: Set<String> = []
                let songItems = artist.songs.filter { seen.insert($0.trackID).inserted }.map { ArtistItem.song(id: $0.trackID) }
                snapshot.appendItems(songItems, toSection: .songs)
            }
        case let .loading(placeholders):
            snapshot.appendSections([.status])
            snapshot.appendItems((0 ..< (placeholders ?? 0)).map { ArtistItem.skeleton(index: $0) }, toSection: .status)
        case .message:
            snapshot.appendSections([.status])
            snapshot.appendItems([.message], toSection: .status)
        }

        let current = dataSource.snapshot()
        let wasShowingMessage = current.indexOfItem(.message) != nil
        var reconfigure = changedItems.filter { current.indexOfItem($0) != nil && snapshot.indexOfItem($0) != nil }
        if wasShowingMessage, snapshot.indexOfItem(.message) != nil {
            reconfigure.append(.message)
        }
        snapshot.reconfigureItems(Array(Set(reconfigure)))
        // In place, without animation, keeping the first visible row where
        // it is (UI 8, rule 4).
        AnchoredSnapshotApplier.apply(snapshot, to: dataSource, in: tableView, topItem: .header)
        hasAppliedInitialData = true
        if wasShowingMessage, state.content == .tracks {
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        }
    }

    private func reconfigureSongCells() {
        guard hasAppliedInitialData, let dataSource else { return }
        var snapshot = dataSource.snapshot()
        let songs = snapshot.itemIdentifiers.filter {
            if case .song = $0 {
                return true
            }
            return false
        }
        guard !songs.isEmpty else { return }
        snapshot.reconfigureItems(songs)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func reloadHeader() {
        guard hasAppliedInitialData, var snapshot = dataSource?.snapshot(),
              snapshot.indexOfItem(.header) != nil,
              headerContent() != shownHeader
        else { return }
        snapshot.reconfigureItems([.header])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // MARK: - Header

    func headerContent() -> MediaHeaderContent {
        let buttons: [MediaHeaderButton] = artist.isPlayable ? [
            MediaHeaderButton(id: "play", title: String(localized: "Play"), systemImage: "play.fill"),
            MediaHeaderButton(id: "shuffle", title: String(localized: "Shuffle"), systemImage: "shuffle"),
        ] : []
        return MediaHeaderContent(
            title: artist.displayName,
            subtitle: "",
            detail: LibrarySummaryText.artistCounts(albums: artist.ownAlbums.count, songs: artist.songCount),
            artworkURL: artist.artwork?.displayURL(paths: environment.paths, apiClient: environment.apiClient, size: 600),
            placeholderSymbol: ArtistMenuProvider.symbol,
            isArtworkCircular: true,
            buttons: buttons,
        )
    }

    private func handleHeaderButton(_ id: String) {
        switch id {
        case "play":
            playArtist(shuffle: false)
        case "shuffle":
            playArtist(shuffle: true)
        default:
            break
        }
    }

    // MARK: - Table

    private func configureTableView() {
        tableView.delegate = self
        tableView.register(MediaHeaderCell.self, forCellReuseIdentifier: MediaHeaderCell.reuseID)
        tableView.register(MediaSectionTitleCell.self, forCellReuseIdentifier: MediaSectionTitleCell.reuseID)
        tableView.register(AlbumShelfCell.self, forCellReuseIdentifier: AlbumShelfCell.reuseID)
        tableView.register(AmSongCell.self, forCellReuseIdentifier: AmSongCell.reuseID)
        tableView.register(AlbumTrackSkeletonCell.self, forCellReuseIdentifier: AlbumTrackSkeletonCell.reuseID)
        tableView.register(AlbumMessageCell.self, forCellReuseIdentifier: AlbumMessageCell.reuseID)
        tableView.estimatedRowHeight = 64
        tableView.sectionHeaderTopPadding = 0
        tableView.contentInset.bottom = InterfaceStyle.Spacing.medium
        configureDragAndDrop()
        configureDetailTableView(backgroundColor: .systemBackground)
    }

    private func configureDataSource() {
        dataSource = UITableViewDiffableDataSource<ArtistSection, ArtistItem>(tableView: tableView) {
            [weak self] tableView, indexPath, item in
            guard let self else { return UITableViewCell() }
            return cell(for: item, at: indexPath, in: tableView)
        }
        dataSource.defaultRowAnimation = .fade
    }

    private func cell(for item: ArtistItem, at indexPath: IndexPath, in tableView: UITableView) -> UITableViewCell {
        switch item {
        case .header:
            guard let cell = tableView.dequeueReusableCell(withIdentifier: MediaHeaderCell.reuseID, for: indexPath) as? MediaHeaderCell else {
                return UITableViewCell()
            }
            let content = headerContent()
            shownHeader = content
            cell.configure(content)
            cell.onButtonTap = { [weak self] id in self?.handleHeaderButton(id) }
            return cell

        case let .title(section):
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: MediaSectionTitleCell.reuseID, for: indexPath,
            ) as? MediaSectionTitleCell else {
                return UITableViewCell()
            }
            cell.configure(title: Self.title(for: section), showsShowAll: section == .songs && artist.songCount > artist.songs.count)
            cell.onShowAll = { [weak self] in self?.showAllSongs() }
            return cell

        case let .shelf(section):
            guard let cell = tableView.dequeueReusableCell(withIdentifier: AlbumShelfCell.reuseID, for: indexPath) as? AlbumShelfCell else {
                return UITableViewCell()
            }
            cell.onSelect = { [weak self] album in self?.openAlbum(album) }
            // The full album menu (plan §4.5); Go to Artist leaves out
            // this page's artist. VoiceOver gets it too (review-p3 M3).
            cell.contextMenuProvider = { [weak self] album in
                self?.menus.contextMenu(.album(AlbumRef(album)), rowKey: "\(section):\(album.id)")
            }
            cell.accessibilityActionsProvider = { [weak self] view, album in
                self?.menus.applyAccessibilityActions(to: view, for: .album(AlbumRef(album)))
            }
            cell.dragItemsProvider = { [weak self] album, session in
                self?.menus.dragItems(for: .album(AlbumRef(album)), adding: session) ?? []
            }
            cell.configure(items: shelfItems(for: section))
            cell.onHoldChange = { [weak self] reason, isActive in
                if isActive {
                    self?.model.beginHolding(reason)
                } else {
                    self?.model.endHolding(reason)
                }
            }
            return cell

        case let .song(id):
            guard let cell = tableView.dequeueReusableCell(withIdentifier: AmSongCell.reuseID, for: indexPath) as? AmSongCell else {
                return UITableViewCell()
            }
            if let song = songsByID[id] {
                cell.configure(content: SongRowContent(
                    song: song,
                    artworkURL: environment.paths.cachedArtworkURL(for: song.trackID),
                    pageArtistKey: reference.key,
                ))
                cell.setNowPlaying(environment.playbackController.latestSnapshot.currentTrack?.id == song.trackID)
                menus.applyAccessibilityActions(to: cell, for: .song(SongRef(song)), playContext: shownSongs)
            }
            return cell

        case .skeleton:
            let cell = tableView.dequeueReusableCell(withIdentifier: AlbumTrackSkeletonCell.reuseID, for: indexPath)
            cell.isUserInteractionEnabled = false
            return cell

        case .message:
            guard let cell = tableView.dequeueReusableCell(withIdentifier: AlbumMessageCell.reuseID, for: indexPath) as? AlbumMessageCell,
                  case let .message(message) = model.state.content
            else {
                return UITableViewCell()
            }
            cell.configure(message: message, subject: .artist) { [weak self] in
                self?.performMessageAction(for: message)
            }
            return cell
        }
    }

    static func title(for section: ArtistSection) -> String {
        switch section {
        case .albums: String(localized: "Albums")
        case .appearsOn: String(localized: "Appears On")
        case .songs: String(localized: "Songs")
        case .header, .status: ""
        }
    }

    func shelfItems(for section: ArtistSection) -> [AlbumShelfItem] {
        albums(for: section).map { album in
            AlbumShelfItem(
                album: album,
                detail: Self.shelfDetail(for: album, in: section),
                artworkURL: album.artwork?.displayURL(paths: environment.paths, apiClient: environment.apiClient, size: 400),
            )
        }
    }

    /// The year under an artist's own album; the album artist under one it
    /// appears on.
    private static func shelfDetail(for album: ResolvedArtistAlbum, in section: ArtistSection) -> String {
        if section == .appearsOn {
            return album.artistName.nilIfEmpty ?? String(localized: "Unknown Artist")
        }
        if let year = album.year {
            return String(year)
        }
        let count = album.displayTrackCount
        return count > 0 ? LibrarySummaryText.songCount(count) : ""
    }

    private func performMessageAction(for message: ArtistPageModel.Message) {
        switch message {
        case .offline, .unreachable:
            model.retry()
        case .noServer:
            (view.window?.rootViewController as? MainController)?.openSettings()
        case .notFound:
            break
        }
    }

    // MARK: - Navigation

    func openAlbum(_ album: ResolvedArtistAlbum) {
        menus.navigator.open(.album(album.reference))
    }

    private func showAllSongs() {
        let songs = SongsViewController(environment: environment, artist: ArtistReference(
            key: reference.key,
            name: artist.displayName,
            serverID: artist.serverArtistIDs.first,
        ))
        navigationController?.pushViewController(songs, animated: true)
    }

    /// Fills `playbackRows` off the main thread; a newer read wins.
    func refreshPlaybackRows() {
        playbackRowsToken += 1
        let token = playbackRowsToken
        let key = reference.key
        guard !key.isEmpty || artist.isInLibrary else {
            playbackRows = []
            return
        }
        let databaseManager = environment.databaseManager
        Task { [weak self] in
            let rows: [LibrarySongRow]
            do {
                rows = try await databaseManager.read { try $0.artistPlaybackQueue(key: key) }
            } catch {
                AppLog.error("ArtistDetailViewController", "artistPlaybackQueue failed error=\(error)")
                return
            }
            guard let self, token == playbackRowsToken else { return }
            playbackRows = rows
            navigationItem.rightBarButtonItem?.menu = buildNavigationMenu()
        }
    }
}

/// A rebuilt artist page shows the library after its first read, so a fold
/// restores its scroll position only once its rows are in.
extension ArtistDetailViewController: ScrollRestoreReadiness {
    var isReadyForScrollRestore: Bool {
        guard hasAppliedInitialData else { return false }
        if case .loading = model.state.content {
            return false
        }
        return true
    }
}
