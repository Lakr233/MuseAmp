//
//  AlbumDetailViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import MuseAmpDatabaseKit
import SubsonicClientKit
import UIKit

nonisolated enum AlbumSection: Hashable {
    case header
    /// The songs of a one-disc album, or placeholders and messages.
    case tracks
    /// One disc of an album with two or more (UI 7.1).
    case disc(Int)
    /// The album's details, then "More by" (UI 7.1) when it has albums.
    case footer
}

nonisolated enum AlbumItem: Hashable {
    case header
    case skeleton(index: Int)
    case message
    /// `ResolvedAlbumTrack.id`: song ID and occurrence, never the position.
    case track(id: String)
    case footer
    case moreByTitle
    case moreByShelf
}

/// The album page. Its data comes from `AlbumPageModel`, which reads the
/// library, the catalog cache and the server through `LibraryResolver`, so
/// an album known on the device opens without a network.
@MainActor
class AlbumDetailViewController: MediaDetailViewController {
    let reference: AlbumReference
    let environment: AppEnvironment
    let apiClient: APIClient
    let model: AlbumPageModel
    /// The album as the header, footer and menus read it.
    var album: CatalogAlbum
    /// The rows as server songs, in row order, for menus and playback.
    var tracks: [CatalogSong] = []
    var tracksByID: [String: CatalogSong] = [:]
    private(set) var rows: [ResolvedAlbumTrack] = []
    private var rowIndexByID: [String: Int] = [:]
    private(set) var highlightSongIDs: Set<String>
    private var hasAppliedInitialData = false
    /// The table shows the loading state, not yet rows or a message.
    private var isShowingLoading = true
    /// The header's cover, which a device cover can change without
    /// changing `album`.
    private var shownArtwork: ArtworkReference?
    private var hasScrolledToHighlight = false
    /// Set by a delete on this page: the page closes once nothing is left.
    var closesWhenEmpty = false
    /// Stored size of this album's songs, read off the main thread whenever
    /// the songs or the library change. The footer shows it above zero.
    private var localStorageBytes: Int64 = 0
    private var localStorageReadToken = 0
    /// Queued, running and failed downloads of this album's songs.
    private(set) var downloadTasks: [String: ActiveDownloadTask] = [:]
    /// The last header content applied, so equal content skips the cell.
    private var shownHeader: MediaHeaderContent?
    private var shownAvailability: CatalogAvailability?
    /// Up to six other albums by the album artist, from the library and
    /// stored server data; read off the main thread.
    var moreByAlbums: [ResolvedArtistAlbum] = []
    var moreByArtist: ArtistReference?
    var moreByReadToken = 0
    private lazy var pullToRefresh: UIRefreshControl = {
        let control = UIRefreshControl()
        control.addAction(UIAction { [weak self] _ in self?.model.refresh() }, for: .valueChanged)
        return control
    }()

    private var cancellables: Set<AnyCancellable> = []

    var dataSource: UITableViewDiffableDataSource<AlbumSection, AlbumItem>!
    lazy var menus = MediaMenuDependencies(environment: environment, viewController: self)

    init(reference: AlbumReference, environment: AppEnvironment) {
        self.reference = reference
        self.environment = environment
        apiClient = environment.apiClient
        highlightSongIDs = Set(reference.highlightSongIDs)
        model = AlbumPageModel(
            reference: reference,
            resolver: environment.libraryResolver,
            monitor: environment.serverAvailability,
        )
        album = Self.catalogAlbum(for: model.state.album, environment: environment)
        super.init(tableStyle: .grouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityIdentifier = "detail.album"
        title = album.attributes.name
        navigationItem.largeTitleDisplayMode = .never

        configureNavBar()
        configureTableView()
        configureDataSource()

        model.onStateChange = { [weak self] state in
            self?.apply(state)
        }
        model.onDownloadedSongsChange = { [weak self] in
            self?.refreshDownloadMarks()
        }
        model.onUpdateEnded = { [weak self] in
            self?.pullToRefresh.endRefreshing()
        }
        apply(model.state)
        model.start()
        observeDownloadTasks()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessibilityFocus(_:)),
            name: UIAccessibility.elementFocusedNotification,
            object: nil,
        )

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

        LibraryUI.observeCleanSongTitle(in: &cancellables) { [weak self] in
            LibraryUI.reconfigureAllItems(in: self?.dataSource)
        }

        observeDetailPlaybackTrackChange(
            playbackController: environment.playbackController,
            in: &cancellables,
        ) { [weak self] in
            self?.reconfigureTrackCells()
        }
    }

    @MainActor deinit {
        NotificationCenter.default.removeObserver(self, name: .libraryDidSync, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIAccessibility.elementFocusedNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshDownloadStateUI()
        // Back from the artist page, "More by" picks up what it fetched.
        if hasAppliedInitialData {
            refreshMoreBy(for: model.state.album, force: true)
        }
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
        refreshDownloadStateUI()
        refreshMoreBy(for: model.state.album, force: true)
        model.libraryDidChange(notification.userInfo?[AppNotificationUserInfoKey.libraryChange] as? LibraryChange)
    }

    @objc private func handleDidBecomeActive() {
        model.appDidBecomeActive()
    }

    /// VoiceOver inside the rows holds updates, so the focused row does not
    /// move or change under the listener (UI 8, rule 3).
    @objc private func handleAccessibilityFocus(_ notification: Notification) {
        let focused = notification.userInfo?[UIAccessibility.focusedElementUserInfoKey] as? UIView
        let isInRows = focused.map { view in
            var current: UIView? = view
            while let candidate = current, candidate !== tableView {
                if candidate is AlbumTrackCell || candidate is AlbumShelfCell {
                    return true
                }
                current = candidate.superview
            }
            return false
        } ?? false
        if isInRows {
            model.beginHolding(.accessibilityFocus)
        } else {
            model.endHolding(.accessibilityFocus)
        }
    }

    func refreshDownloadStateUI() {
        refreshDownloadMarks()
        refreshNavBarMenu()
        refreshLocalStorageSize()
    }

    /// Marks and header buttons from the newest download state; row order
    /// and contents stay as published.
    private func refreshDownloadMarks() {
        reconfigureTrackCells()
        reloadHeader()
    }

    /// Keeps the tasks of this album's songs; returns the songs whose task
    /// changed.
    @discardableResult
    private func updateDownloadTasks(from tasks: [ActiveDownloadTask]) -> Set<String> {
        let songIDs = Set(rows.map(\.songID))
        var relevant: [String: ActiveDownloadTask] = [:]
        for task in tasks where songIDs.contains(task.trackID) {
            relevant[task.trackID] = task
        }
        guard relevant != downloadTasks else {
            return []
        }
        let changedIDs = Set(relevant.keys).union(downloadTasks.keys).filter { relevant[$0] != downloadTasks[$0] }
        downloadTasks = relevant
        return changedIDs
    }

    private func observeDownloadTasks() {
        environment.downloadManager.tasksPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tasks in
                self?.downloadTasksDidChange(tasks)
            }
            .store(in: &cancellables)
    }

    private func downloadTasksDidChange(_ tasks: [ActiveDownloadTask]) {
        let changedIDs = updateDownloadTasks(from: tasks)
        guard !changedIDs.isEmpty, hasAppliedInitialData, let dataSource else {
            return
        }
        var snapshot = dataSource.snapshot()
        let items = rows.filter { changedIDs.contains($0.songID) }
            .map { AlbumItem.track(id: $0.id) }
            .filter { snapshot.indexOfItem($0) != nil }
        var reconfigure = items
        if snapshot.indexOfItem(.header) != nil, headerContent(for: model.state) != shownHeader {
            reconfigure.append(.header)
        }
        guard !reconfigure.isEmpty else {
            return
        }
        snapshot.reconfigureItems(reconfigure)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    /// Whether this page shows the album `reference` names, so opening it
    /// again highlights instead of pushing a copy.
    func shows(_ reference: AlbumReference) -> Bool {
        if reference == self.reference {
            return true
        }
        if let albumID = reference.albumID {
            return albumID == model.resolvedAlbumID
        }
        if let songID = reference.songID {
            return rowIndexByID.keys.contains { $0.hasPrefix("\(songID)#") } || songID == self.reference.songID
        }
        return false
    }

    func highlight(songIDs: [String]) {
        guard !songIDs.isEmpty else {
            return
        }
        highlightSongIDs = Set(songIDs)
        reconfigureTrackCells()
        hasScrolledToHighlight = false
        scrollToHighlightedSongIfNeeded()
    }

    // MARK: - State

    private func apply(_ state: AlbumPageModel.State) {
        let previousRows = rows
        let previousAlbum = album
        let previousArtwork = shownArtwork
        shownArtwork = state.album.artwork
        rows = state.album.tracks
        rowIndexByID = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        tracks = rows.map { Self.catalogSong(for: $0, album: state.album, environment: environment) }
        tracksByID = tracks.reduce(into: [:]) { result, track in
            if result[track.id] == nil {
                result[track.id] = track
            }
        }
        album = Self.catalogAlbum(for: state.album, environment: environment)
        title = album.attributes.name
        refreshNavBarMenu()
        let changedDownloads = updateDownloadTasks(from: environment.downloadManager.tasksPublisher.value)
        updatePullToRefresh(state)
        let previousAvailability = shownAvailability
        shownAvailability = state.album.availability

        guard dataSource != nil else {
            return
        }
        var changedItems: [AlbumItem] = AlbumPagePresentation.rowsToReconfigure(
            previous: previousRows,
            current: rows,
            previousAvailability: previousAvailability,
            availability: state.album.availability,
            changedSongIDs: changedDownloads,
        ).map { .track(id: $0) }
        if previousAlbum.attributes != album.attributes || previousArtwork != shownArtwork
            || headerContent(for: state) != shownHeader
        {
            changedItems.append(.header)
        }
        applySnapshot(state: state, reconfiguring: changedItems)
        refreshMoreBy(for: state.album, force: false)

        if previousRows.map(\.songID) != rows.map(\.songID) {
            refreshLocalStorageSize()
        }
        if closesWhenEmpty, rows.isEmpty, !state.isRefreshing {
            navigationController?.popViewController(animated: true)
            return
        }
        scrollToHighlightedSongIfNeeded()
    }

    private func refreshLocalStorageSize() {
        localStorageReadToken += 1
        let token = localStorageReadToken
        let trackIDs = Set(rows.map(\.songID))
        guard !trackIDs.isEmpty else {
            applyLocalStorageSize(0)
            return
        }
        let databaseManager = environment.databaseManager
        Task { [weak self] in
            let bytes: Int64
            do {
                bytes = try await databaseManager.read { try $0.storageSize(forTrackIDs: trackIDs) }
            } catch {
                AppLog.error("AlbumDetailViewController", "refreshLocalStorageSize failed error=\(error)")
                return
            }
            guard let self, token == localStorageReadToken else { return }
            applyLocalStorageSize(bytes)
        }
    }

    private func applyLocalStorageSize(_ bytes: Int64) {
        guard bytes != localStorageBytes else { return }
        localStorageBytes = bytes
        guard hasAppliedInitialData, var snapshot = dataSource?.snapshot(),
              snapshot.indexOfItem(.footer) != nil
        else { return }
        snapshot.reconfigureItems([.footer])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // MARK: - Nav Bar

    private func configureNavBar() {
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: buildAddMenu(),
        )
        navigationItem.rightBarButtonItem?.isEnabled = !tracks.isEmpty
    }

    func refreshNavBarMenu() {
        navigationItem.rightBarButtonItem?.menu = buildAddMenu()
        navigationItem.rightBarButtonItem?.isEnabled = !tracks.isEmpty
    }

    // MARK: - Table View

    private func configureTableView() {
        tableView.delegate = self
        tableView.register(MediaHeaderCell.self, forCellReuseIdentifier: MediaHeaderCell.reuseID)
        tableView.register(AlbumTrackCell.self, forCellReuseIdentifier: AlbumTrackCell.reuseID)
        tableView.register(
            AlbumTrackSkeletonCell.self, forCellReuseIdentifier: AlbumTrackSkeletonCell.reuseID,
        )
        tableView.register(AlbumMessageCell.self, forCellReuseIdentifier: AlbumMessageCell.reuseID)
        tableView.register(DetailFooterCell.self, forCellReuseIdentifier: DetailFooterCell.reuseID)
        tableView.register(MediaSectionTitleCell.self, forCellReuseIdentifier: MediaSectionTitleCell.reuseID)
        tableView.register(AlbumShelfCell.self, forCellReuseIdentifier: AlbumShelfCell.reuseID)
        tableView.estimatedRowHeight = 48
        tableView.sectionHeaderTopPadding = 0
        configureDetailTableView(backgroundColor: .systemBackground)
    }

    /// Pull to refresh exists on pages with a server album (UI 8, rule 8).
    private func updatePullToRefresh(_ state: AlbumPageModel.State) {
        let album = state.album
        let hasServerAlbum = !album.reference.isLocalOnly
            && (album.albumID.map(\.isKnownAlbumID) ?? (album.reference.songID != nil))
            && album.availability != .notConfigured
        if hasServerAlbum, tableView.refreshControl == nil {
            tableView.refreshControl = pullToRefresh
        } else if !hasServerAlbum, tableView.refreshControl != nil, !pullToRefresh.isRefreshing {
            tableView.refreshControl = nil
        }
    }

    // MARK: - Header and footer

    func headerContent(for state: AlbumPageModel.State) -> MediaHeaderContent {
        let resolved = state.album
        return MediaHeaderContent(
            title: album.attributes.name,
            subtitle: album.attributes.artistName,
            subtitleLinks: resolved.isCompilation ? [] : resolved.artists.map { MediaHeaderLink(id: $0.key, title: $0.name) },
            detail: AlbumPagePresentation.headerDetail(year: resolved.year, rows: resolved.tracks),
            artworkURL: resolved.artwork?.displayURL(
                paths: environment.paths,
                apiClient: environment.apiClient,
                size: 600,
            ),
            placeholderSymbol: "square.stack.fill",
            buttons: headerActions(for: resolved).map(Self.headerButton),
        )
    }

    func headerActions(for resolved: ResolvedAlbum) -> [AlbumHeaderAction] {
        AlbumPagePresentation.headerActions(
            songIDs: resolved.tracks.map(\.songID),
            downloaded: model.downloadedSongIDs,
            activeDownloads: Set(downloadTasks.values.filter { $0.state != .failed }.map(\.trackID)),
        )
    }

    private static func headerButton(for action: AlbumHeaderAction) -> MediaHeaderButton {
        switch action {
        case let .play(isEnabled):
            MediaHeaderButton(id: "play", title: String(localized: "Play"), systemImage: "play.fill", isEnabled: isEnabled)
        case let .shuffle(isEnabled):
            MediaHeaderButton(id: "shuffle", title: String(localized: "Shuffle"), systemImage: "shuffle", isEnabled: isEnabled)
        case .download:
            MediaHeaderButton(id: "download", title: String(localized: "Download"), systemImage: "arrow.down.circle", style: .prominent)
        case let .downloadMore(count):
            MediaHeaderButton(
                id: "download",
                title: String(localized: "Download \(count) More"),
                systemImage: "arrow.down.circle",
                isSecondary: true,
            )
        case let .downloading(downloaded, total):
            MediaHeaderButton(
                id: "downloads",
                title: String(format: String(localized: "%1$lld of %2$lld downloaded"), downloaded, total),
                systemImage: "arrow.down.circle.dotted",
                isSecondary: true,
            )
        }
    }

    private func handleHeaderButton(_ id: String) {
        switch id {
        case "play":
            playAlbum()
        case "shuffle":
            playAlbum(shuffle: true)
        case "download":
            saveToLibrary()
        case "downloads":
            openDownloads()
        default:
            break
        }
    }

    func openDownloads() {
        navigationController?.pushViewController(DownloadsViewController(environment: environment), animated: true)
    }

    /// Count and minutes describe the rows on the page (UI 7.6); the stored
    /// size appears once it has been read off the main thread.
    private func albumFooterText() -> String? {
        var lines: [String] = []
        if let summary = AlbumPagePresentation.footerSummary(rows: rows) {
            lines.append(summary)
        }
        if localStorageBytes > 0 {
            lines.append(
                String(
                    format: String(localized: "Local Storage: %@"),
                    ByteCountFormatter.string(
                        fromByteCount: localStorageBytes,
                        countStyle: .file,
                    ),
                ),
            )
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: - Diffable Data Source

    private func configureDataSource() {
        dataSource = UITableViewDiffableDataSource<AlbumSection, AlbumItem>(
            tableView: tableView,
        ) {
            [weak self] (tableView: UITableView, indexPath: IndexPath, item: AlbumItem)
            -> UITableViewCell? in
            guard let self else { return UITableViewCell() }

            switch item {
            case .header:
                guard let cell = tableView.dequeueReusableCell(
                    withIdentifier: MediaHeaderCell.reuseID, for: indexPath,
                ) as? MediaHeaderCell else {
                    return UITableViewCell()
                }
                let content = headerContent(for: model.state)
                shownHeader = content
                cell.configure(content)
                cell.onButtonTap = { [weak self] id in self?.handleHeaderButton(id) }
                cell.onSubtitleLink = { [weak self] key in self?.openArtist(key: key) }
                return cell

            case .skeleton:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: AlbumTrackSkeletonCell.reuseID, for: indexPath,
                )
                cell.isUserInteractionEnabled = false
                return cell

            case .message:
                guard let cell = tableView.dequeueReusableCell(
                    withIdentifier: AlbumMessageCell.reuseID, for: indexPath,
                ) as? AlbumMessageCell,
                    case let .message(message) = model.state.content
                else {
                    return UITableViewCell()
                }
                cell.configure(message: message) { [weak self] in
                    self?.performMessageAction(for: message)
                }
                return cell

            case let .track(id):
                guard
                    let cell = tableView.dequeueReusableCell(
                        withIdentifier: AlbumTrackCell.reuseID, for: indexPath,
                    ) as? AlbumTrackCell
                else {
                    return UITableViewCell()
                }
                if let index = rowIndexByID[id], tracks.indices.contains(index) {
                    cell.configure(trackContent(for: rows[index], at: index))
                    let song = tracks[index]
                    cell.onDownload = { [weak self] in self?.saveTrackToLibrary(song) }
                }
                return cell

            case .footer:
                guard let cell = tableView.dequeueReusableCell(
                    withIdentifier: DetailFooterCell.reuseID, for: indexPath,
                ) as? DetailFooterCell else {
                    return UITableViewCell()
                }
                cell.configure(text: albumFooterText(), audioTraits: album.attributes.audioTraits ?? [])
                cell.isUserInteractionEnabled = false
                return cell

            case .moreByTitle, .moreByShelf:
                return moreByCell(for: item, at: indexPath, in: tableView)
            }
        }

        dataSource.defaultRowAnimation = .fade
    }

    /// The mark comes from the newest download state, even while the row
    /// list itself is held back.
    func trackMark(for row: ResolvedAlbumTrack) -> AlbumTrackMark {
        let task = downloadTasks[row.songID]
        return AlbumPagePresentation.mark(
            isDownloaded: model.downloadedSongIDs.contains(row.songID),
            downloadState: task?.state,
            progress: task?.progress ?? 0,
            availability: model.state.album.availability,
        )
    }

    private func trackContent(for row: ResolvedAlbumTrack, at index: Int) -> AlbumTrackCell.Content {
        let nowPlayingID = environment.playbackController.latestSnapshot.currentTrack?.id
        let resolved = model.state.album
        return AlbumTrackCell.Content(
            number: row.trackNumber ?? (index + 1),
            title: tracks.indices.contains(index) ? tracks[index].attributes.name : row.title,
            artistName: AlbumPagePresentation.showsArtist(of: row, in: resolved) ? row.artistName : nil,
            durationSeconds: row.durationSeconds,
            isExplicit: row.isExplicit,
            mark: trackMark(for: row),
            isHighlighted: highlightSongIDs.contains(row.songID),
            isPlaying: row.songID == nowPlayingID,
        )
    }

    func applySnapshot(state: AlbumPageModel.State, reconfiguring changedItems: [AlbumItem]) {
        var snapshot = NSDiffableDataSourceSnapshot<AlbumSection, AlbumItem>()

        snapshot.appendSections([.header])
        snapshot.appendItems([.header], toSection: .header)

        switch state.content {
        case .tracks:
            for disc in AlbumPagePresentation.discs(of: rows) {
                let section: AlbumSection = disc.number.map { .disc($0) } ?? .tracks
                snapshot.appendSections([section])
                snapshot.appendItems(disc.rows.map { AlbumItem.track(id: $0.id) }, toSection: section)
            }
        case let .loading(placeholders):
            snapshot.appendSections([.tracks])
            let count = placeholders ?? 0
            snapshot.appendItems((0 ..< count).map { AlbumItem.skeleton(index: $0) }, toSection: .tracks)
        case .message:
            snapshot.appendSections([.tracks])
            snapshot.appendItems([.message], toSection: .tracks)
        case .empty:
            snapshot.appendSections([.tracks])
        }

        let showsFooter = state.content == .tracks || state.content == .empty
        if showsFooter {
            snapshot.appendSections([.footer])
            snapshot.appendItems([.footer], toSection: .footer)
        }
        // "More by" rides in the footer's section: a section of its own
        // would add the table's section gap above its title.
        if showsFooter, !moreByAlbums.isEmpty {
            snapshot.appendItems([.moreByTitle, .moreByShelf], toSection: .footer)
        }

        let current = dataSource.snapshot()
        let wasShowingMessage = current.indexOfItem(.message) != nil
        var reconfigure = changedItems.filter { current.indexOfItem($0) != nil && snapshot.indexOfItem($0) != nil }
        if showsFooter, current.indexOfItem(.footer) != nil {
            reconfigure.append(.footer)
        }
        if snapshot.indexOfItem(.message) != nil, wasShowingMessage {
            reconfigure.append(.message)
        }
        snapshot.reconfigureItems(reconfigure)

        // Later updates land in place without animation and keep the first
        // visible row where it is, so rows on screen do not move under the
        // user.
        AnchoredSnapshotApplier.apply(snapshot, to: dataSource, in: tableView, topItem: .header)
        hasAppliedInitialData = true
        if case .loading = state.content {
            isShowingLoading = true
        } else {
            isShowingLoading = false
        }
        if wasShowingMessage, state.content == .tracks {
            // Only the change from message to content moves VoiceOver.
            UIAccessibility.post(notification: .layoutChanged, argument: nil)
        }
    }

    func reloadHeader() {
        guard hasAppliedInitialData, var snapshot = dataSource?.snapshot(),
              snapshot.indexOfItem(.header) != nil,
              headerContent(for: model.state) != shownHeader
        else { return }
        snapshot.reconfigureItems([.header])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func reconfigureTrackCells() {
        guard hasAppliedInitialData, let dataSource else { return }
        var snapshot = dataSource.snapshot()
        let trackItems = snapshot.itemIdentifiers.filter {
            if case .track = $0 {
                return true
            }
            return false
        }
        guard !trackItems.isEmpty else { return }
        snapshot.reconfigureItems(trackItems)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func performMessageAction(for message: AlbumPageModel.Message) {
        switch message {
        case .offline, .unreachable:
            model.retry()
        case .noServer:
            (view.window?.rootViewController as? MainController)?.selectDestination(.settings)
        case .notFound:
            break
        }
    }

    private func scrollToHighlightedSongIfNeeded() {
        guard !hasScrolledToHighlight, !highlightSongIDs.isEmpty, let dataSource else { return }
        let snapshot = dataSource.snapshot()
        for item in snapshot.itemIdentifiers {
            guard case let .track(id) = item,
                  let index = rowIndexByID[id],
                  rows.indices.contains(index),
                  highlightSongIDs.contains(rows[index].songID),
                  let indexPath = dataSource.indexPath(for: item)
            else { continue }
            hasScrolledToHighlight = true
            Interface.springAnimate {
                self.tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
            }
            return
        }
    }

    /// "Disc 2" over each disc of an album with two or more.
    func discNumber(forSection section: Int) -> Int? {
        let sections = dataSource?.snapshot().sectionIdentifiers ?? []
        guard sections.indices.contains(section), case let .disc(number) = sections[section] else {
            return nil
        }
        return number
    }

    /// The row's song, as the menus, playback and download code read it.
    func row(at indexPath: IndexPath) -> (row: ResolvedAlbumTrack, song: CatalogSong)? {
        guard let item = dataSource?.itemIdentifier(for: indexPath),
              case let .track(id) = item,
              let index = rowIndexByID[id],
              rows.indices.contains(index),
              tracks.indices.contains(index)
        else {
            return nil
        }
        return (rows[index], tracks[index])
    }

    func rowIndex(forItemID id: String) -> Int? {
        rowIndexByID[id]
    }
}

// MARK: - Resolved album to the models the page's cells read

extension AlbumDetailViewController {
    /// Server covers in the shape the catalog gives them (a ready URL plus
    /// the cover art ID that is stored). A cover from the device has no
    /// such shape: songs carry none, so a playlist saved from this page
    /// never stores a file URL; the header shows it through `artwork`.
    static func catalogArtwork(_ reference: ArtworkReference?, apiClient: APIClient) -> Artwork? {
        switch reference {
        case let .server(coverArtID):
            let url = apiClient.artworkURL(coverArtID: coverArtID, width: 600, height: 600)
            return Artwork(width: nil, height: nil, url: url?.absoluteString, coverArtID: coverArtID)
        case let .legacyURL(url):
            return Artwork(width: nil, height: nil, url: url)
        case .localTrack, nil:
            return nil
        }
    }

    /// While only the opener's hints are known, empty texts stay empty
    /// instead of reading "Unknown Album".
    static func catalogAlbum(for resolved: ResolvedAlbum, environment: AppEnvironment) -> CatalogAlbum {
        let onlyHints = resolved.sources == [.hints]
        return CatalogAlbum(
            id: resolved.albumID ?? "",
            type: "albums",
            href: nil,
            attributes: CatalogAlbumAttributes(
                artistName: onlyHints && resolved.artistLine.isEmpty ? "" : resolved.displayArtistLine,
                name: onlyHints && resolved.title.isEmpty ? "" : resolved.displayTitle,
                trackCount: resolved.tracks.isEmpty ? nil : resolved.tracks.count,
                releaseDate: resolved.year.map(String.init),
                genreNames: resolved.genre.map { [$0] },
                artwork: catalogArtwork(resolved.artwork, apiClient: environment.apiClient),
            ),
            relationships: nil,
        )
    }

    static func catalogSong(for row: ResolvedAlbumTrack, album: ResolvedAlbum, environment: AppEnvironment) -> CatalogSong {
        let apiClient = environment.apiClient
        let artwork = catalogArtwork(row.artwork, apiClient: apiClient)
            ?? catalogArtwork(ArtworkReference(artwork: row.catalogSong?.attributes.artwork), apiClient: apiClient)
            ?? catalogArtwork(album.artwork, apiClient: apiClient)
        let albumName = album.displayTitle
        return CatalogSong(
            id: row.songID,
            type: "songs",
            href: nil,
            attributes: CatalogSongAttributes(
                name: row.title,
                artistName: row.artistName.nilIfEmpty ?? album.displayArtistLine,
                albumName: albumName,
                durationInMillis: row.durationSeconds.map { Int(($0 * 1000).rounded()) },
                trackNumber: row.trackNumber,
                discNumber: row.discNumber,
                contentRating: row.isExplicit ? "explicit" : nil,
                artwork: artwork,
            ),
            relationships: album.albumID.map { albumID in
                CatalogSongRelationships(albums: ResourceList(href: nil, next: nil, data: [
                    CatalogAlbum(
                        id: albumID,
                        type: "albums",
                        href: nil,
                        attributes: CatalogAlbumAttributes(artistName: album.displayArtistLine, name: albumName),
                        relationships: nil,
                    ),
                ]))
            },
        )
    }
}

/// A rebuilt album page reads the library and the catalog cache before its
/// rows appear, so a fold restores its scroll position only after that.
extension AlbumDetailViewController: ScrollRestoreReadiness {
    var isReadyForScrollRestore: Bool {
        !isShowingLoading
    }
}
