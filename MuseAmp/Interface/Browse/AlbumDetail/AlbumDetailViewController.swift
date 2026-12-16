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

nonisolated enum AlbumSection: Int, Hashable {
    case header
    case tracks
    case footer
}

nonisolated enum AlbumItem: Hashable {
    case header
    case skeleton(index: Int)
    case message
    /// `ResolvedAlbumTrack.id`: song ID and occurrence, never the position.
    case track(id: String)
    case footer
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
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshDownloadStateUI()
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
        model.libraryDidChange(notification.userInfo?[AppNotificationUserInfoKey.libraryChange] as? LibraryChange)
    }

    @objc private func handleDidBecomeActive() {
        model.appDidBecomeActive()
    }

    func refreshDownloadStateUI() {
        LibraryUI.reconfigureAllItems(in: dataSource)
        refreshNavBarMenu()
        refreshLocalStorageSize()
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

        guard dataSource != nil else {
            return
        }
        let previousByID = Dictionary(previousRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changedItems: [AlbumItem] = rows.compactMap { row in
            guard let previous = previousByID[row.id], previous != row else {
                return nil
            }
            return .track(id: row.id)
        }
        if previousAlbum.attributes != album.attributes || previousArtwork != shownArtwork {
            changedItems.append(.header)
        }
        applySnapshot(state: state, reconfiguring: changedItems)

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
        tableView.register(AlbumHeaderCell.self, forCellReuseIdentifier: AlbumHeaderCell.reuseID)
        tableView.register(AlbumTrackCell.self, forCellReuseIdentifier: AlbumTrackCell.reuseID)
        tableView.register(
            AlbumTrackSkeletonCell.self, forCellReuseIdentifier: AlbumTrackSkeletonCell.reuseID,
        )
        tableView.register(AlbumMessageCell.self, forCellReuseIdentifier: AlbumMessageCell.reuseID)
        tableView.register(DetailFooterCell.self, forCellReuseIdentifier: DetailFooterCell.reuseID)
        configureDetailTableView(backgroundColor: .systemBackground)
    }

    private static let releaseDateParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let releaseDateDisplay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter
    }()

    /// Count and minutes describe the rows on the page (UI 7.6).
    private func albumFooterText() -> String? {
        let attrs = album.attributes
        var lines: [String] = []

        if let date = attrs.releaseDate,
           let parsed = Self.releaseDateParser.date(from: date)
        {
            lines.append(Self.releaseDateDisplay.string(from: parsed))
        } else if let date = attrs.releaseDate {
            lines.append(date)
        }

        var detailParts: [String] = []
        let totalSeconds = rows.reduce(0) { $0 + ($1.durationSeconds ?? 0) }
        if !rows.isEmpty, totalSeconds > 0 {
            let minutes = Int(totalSeconds) / 60
            detailParts.append(String(localized: "\(rows.count) songs, \(minutes) minutes"))
        }
        if let copyright = attrs.copyright {
            detailParts.append(copyright)
        }
        if let label = attrs.recordLabel {
            detailParts.append(label)
        }
        if !detailParts.isEmpty {
            lines.append(detailParts.joined(separator: " "))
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
                    withIdentifier: AlbumHeaderCell.reuseID, for: indexPath,
                ) as? AlbumHeaderCell else {
                    return UITableViewCell()
                }
                let artworkURL = model.state.album.artwork?.displayURL(
                    paths: environment.paths,
                    apiClient: environment.apiClient,
                    size: 600,
                )
                cell.configure(album: album, artworkURL: artworkURL)
                cell.setButtonsEnabled(!tracks.isEmpty)
                cell.onPlayTapped = { [weak self] in self?.playAlbum() }
                cell.onShuffleTapped = { [weak self] in self?.playAlbum(shuffle: true) }
                cell.isUserInteractionEnabled = true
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
                    let row = rows[index]
                    let nowPlayingID = environment.playbackController.latestSnapshot.currentTrack?.id
                    cell.configure(
                        number: row.trackNumber ?? (index + 1),
                        song: tracks[index],
                        isHighlighted: highlightSongIDs.contains(row.songID),
                        isDownloaded: environment.downloadStore.isDownloaded(trackID: row.songID),
                        isPlaying: row.songID == nowPlayingID,
                    )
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
            }
        }

        dataSource.defaultRowAnimation = .fade
    }

    private func applySnapshot(state: AlbumPageModel.State, reconfiguring changedItems: [AlbumItem]) {
        var snapshot = NSDiffableDataSourceSnapshot<AlbumSection, AlbumItem>()

        snapshot.appendSections([.header])
        snapshot.appendItems([.header], toSection: .header)

        snapshot.appendSections([.tracks])
        switch state.content {
        case .tracks:
            snapshot.appendItems(rows.map { AlbumItem.track(id: $0.id) }, toSection: .tracks)
        case let .loading(placeholders):
            let count = placeholders ?? 0
            snapshot.appendItems((0 ..< count).map { AlbumItem.skeleton(index: $0) }, toSection: .tracks)
        case .message:
            snapshot.appendItems([.message], toSection: .tracks)
        case .empty:
            break
        }

        let showsFooter = state.content == .tracks || state.content == .empty
        if showsFooter {
            snapshot.appendSections([.footer])
            snapshot.appendItems([.footer], toSection: .footer)
        }

        let current = dataSource.snapshot()
        var reconfigure = changedItems.filter { current.indexOfItem($0) != nil && snapshot.indexOfItem($0) != nil }
        if showsFooter, current.indexOfItem(.footer) != nil {
            reconfigure.append(.footer)
        }
        if snapshot.indexOfItem(.message) != nil, current.indexOfItem(.message) != nil {
            reconfigure.append(.message)
        }
        snapshot.reconfigureItems(reconfigure)

        // Later updates land in place without animation, so rows on screen
        // do not move under the user.
        dataSource.apply(snapshot, animatingDifferences: false)
        hasAppliedInitialData = true
    }

    func reloadHeader() {
        guard var snapshot = dataSource?.snapshot() else { return }
        snapshot.reconfigureItems([.header])
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func reconfigureTrackCells() {
        guard hasAppliedInitialData, let dataSource else { return }
        var snapshot = dataSource.snapshot()
        let trackItems = snapshot.itemIdentifiers(inSection: .tracks).filter {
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
        guard snapshot.indexOfSection(.tracks) != nil else { return }
        for item in snapshot.itemIdentifiers(inSection: .tracks) {
            guard case let .track(id) = item,
                  let index = rowIndexByID[id],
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
