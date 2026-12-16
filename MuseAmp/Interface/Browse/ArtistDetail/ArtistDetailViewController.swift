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
final class ArtistDetailViewController: MediaDetailViewController {
    /// Covers in a shelf before Show All; the songs list shows the
    /// resolver's first eight.
    static let shelfLimit = 12
    /// Show All appears from this many albums on, about two screens of
    /// covers on a phone.
    static let showAllThreshold = 6

    let reference: ArtistReference
    let environment: AppEnvironment
    let model: ArtistPageModel
    var dataSource: UITableViewDiffableDataSource<ArtistSection, ArtistItem>!
    lazy var menus = MediaMenuDependencies(environment: environment, viewController: self)

    private(set) var artist: ResolvedArtist
    private(set) var songsByID: [String: LibrarySongRow] = [:]
    /// The artist's whole library queue (newest album first), for Play,
    /// Shuffle and the menus. Read off the main thread when the songs
    /// change.
    var playbackRows: [LibrarySongRow] = []
    private var playbackRowsToken = 0
    private var shownHeader: MediaHeaderContent?
    private var hasAppliedInitialData = false
    /// The album list Show All pushed, kept in step with the page.
    weak var shownAlbumList: ArtistAlbumListViewController?
    private var cancellables: Set<AnyCancellable> = []

    private lazy var pullToRefresh: UIRefreshControl = {
        let control = UIRefreshControl()
        control.addAction(UIAction { [weak self] _ in self?.model.refresh() }, for: .valueChanged)
        return control
    }()

    init(reference: ArtistReference, environment: AppEnvironment) {
        self.reference = reference
        self.environment = environment
        model = ArtistPageModel(
            reference: reference,
            resolver: environment.libraryResolver,
            monitor: environment.serverAvailability,
        )
        artist = model.state.artist
        super.init(tableStyle: .plain)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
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
        apply(model.state)
        model.start()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLibraryDidSync(_:)),
            name: .libraryDidSync,
            object: nil,
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil,
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessibilityFocus(_:)),
            name: UIAccessibility.elementFocusedNotification,
            object: nil,
        )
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

    @MainActor deinit {
        NotificationCenter.default.removeObserver(self, name: .libraryDidSync, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIAccessibility.elementFocusedNotification, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        model.setVisible(true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model.setVisible(false)
    }

    @objc private func handleLibraryDidSync(_ notification: Notification) {
        model.libraryDidChange(notification.userInfo?[AppNotificationUserInfoKey.libraryChange] as? LibraryChange)
        refreshPlaybackRows()
    }

    @objc private func handleDidBecomeActive() {
        model.appDidBecomeActive()
    }

    /// VoiceOver inside the shelves or songs holds updates, so the focused
    /// element does not move under the listener (UI 8, rule 3).
    @objc private func handleAccessibilityFocus(_ notification: Notification) {
        let focused = notification.userInfo?[UIAccessibility.focusedElementUserInfoKey] as? UIView
        var current: UIView? = focused
        var isInContent = false
        while let candidate = current, candidate !== tableView {
            if candidate is AmSongCell || candidate is AlbumShelfCell {
                isInContent = true
                break
            }
            current = candidate.superview
        }
        if isInContent {
            model.beginHolding(.accessibilityFocus)
        } else {
            model.endHolding(.accessibilityFocus)
        }
    }

    // MARK: - State

    private func apply(_ state: ArtistPageModel.State) {
        let previous = artist
        artist = state.artist
        songsByID = Dictionary(state.artist.songs.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        title = artist.displayName
        navigationItem.rightBarButtonItem?.menu = buildNavigationMenu()
        updatePullToRefresh(state)
        if previous.songCount != artist.songCount || previous.isInLibrary != artist.isInLibrary || playbackRowsToken == 0 {
            refreshPlaybackRows()
        }
        shownAlbumList?.update(albums: albums(for: shownAlbumList?.section ?? .albums))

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
        case .items, .empty:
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
        if wasShowingMessage, state.content == .items {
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

    /// Pull to refresh exists while a server could know the artist (UI 8,
    /// rule 8).
    private func updatePullToRefresh(_ state: ArtistPageModel.State) {
        let canRefresh = state.artist.kind == .artist
            && !state.artist.reference.key.isEmpty
            && state.artist.availability != .notConfigured
        if canRefresh, tableView.refreshControl == nil {
            tableView.refreshControl = pullToRefresh
        } else if !canRefresh, tableView.refreshControl != nil, !pullToRefresh.isRefreshing {
            tableView.refreshControl = nil
        }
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
            cell.configure(title: Self.title(for: section), showsShowAll: showsShowAll(section))
            cell.onShowAll = { [weak self] in self?.showAll(section) }
            return cell

        case let .shelf(section):
            guard let cell = tableView.dequeueReusableCell(withIdentifier: AlbumShelfCell.reuseID, for: indexPath) as? AlbumShelfCell else {
                return UITableViewCell()
            }
            cell.configure(items: shelfItems(for: section))
            cell.onSelect = { [weak self] album in self?.openAlbum(album) }
            cell.menuProvider = { [weak self] album in self?.albumMenu(for: album, in: section) }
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

    private func showsShowAll(_ section: ArtistSection) -> Bool {
        switch section {
        case .albums, .appearsOn:
            albums(for: section).count >= Self.showAllThreshold
        case .songs:
            artist.songCount > artist.songs.count
        case .header, .status:
            false
        }
    }

    func shelfItems(for section: ArtistSection) -> [AlbumShelfItem] {
        albums(for: section).prefix(Self.shelfLimit).map { album in
            AlbumShelfItem(
                album: album,
                detail: Self.shelfDetail(for: album, in: section),
                artworkURL: album.artwork?.displayURL(paths: environment.paths, apiClient: environment.apiClient, size: 400),
            )
        }
    }

    /// The year under an artist's own album; the album artist under one it
    /// appears on.
    static func shelfDetail(for album: ResolvedArtistAlbum, in section: ArtistSection) -> String {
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
            (view.window?.rootViewController as? MainController)?.selectDestination(.settings)
        case .notFound:
            break
        }
    }

    // MARK: - Navigation

    func openAlbum(_ album: ResolvedArtistAlbum) {
        menus.navigator.open(.album(album.reference))
    }

    private func showAll(_ section: ArtistSection) {
        switch section {
        case .albums, .appearsOn:
            let list = ArtistAlbumListViewController(
                title: section == .appearsOn
                    ? String(localized: "Appears On")
                    : String(localized: "Albums"),
                section: section,
                albums: albums(for: section),
                environment: environment,
                artistKey: reference.key,
            )
            shownAlbumList = list
            navigationController?.pushViewController(list, animated: true)
        case .songs:
            let songs = SongsViewController(environment: environment, artist: ArtistReference(
                key: reference.key,
                name: artist.displayName,
                serverID: artist.serverArtistIDs.first,
            ))
            navigationController?.pushViewController(songs, animated: true)
        case .header, .status:
            break
        }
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
