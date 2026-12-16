//
//  AlbumDetailViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import MuseAmpDatabaseKit
import UIKit

nonisolated enum AlbumSection: Int, Hashable {
    case header
    case tracks
    case footer
}

nonisolated enum AlbumItem: Hashable {
    case header
    case skeleton(index: Int)
    case track(position: Int, id: String, number: Int)
    case footer
}

@MainActor
class AlbumDetailViewController: MediaDetailViewController {
    var album: CatalogAlbum
    let environment: AppEnvironment
    let apiClient: APIClient
    var tracks: [CatalogSong] = []
    var tracksByID: [String: CatalogSong] = [:]
    var isLoadingTracks = true
    private var hasAppliedInitialData = false
    /// Stored size of this album's songs, read off the main thread whenever
    /// the songs or the library change. The footer shows it above zero.
    private var localStorageBytes: Int64 = 0
    private var localStorageReadToken = 0
    let highlightSongIDs: Set<String>
    let pendingSongID: String?
    private var cancellables: Set<AnyCancellable> = []

    var dataSource: UITableViewDiffableDataSource<AlbumSection, AlbumItem>!
    lazy var menus = MediaMenuDependencies(environment: environment, viewController: self)

    init(album: CatalogAlbum, environment: AppEnvironment, highlightSongs: [String] = []) {
        self.album = album
        pendingSongID = nil
        self.environment = environment
        apiClient = environment.apiClient
        highlightSongIDs = Set(highlightSongs)
        super.init(tableStyle: .grouped)
    }

    init(song: CatalogSong, environment: AppEnvironment) {
        let attrs = CatalogAlbumAttributes(
            artistName: song.attributes.artistName,
            name: song.attributes.albumName ?? song.attributes.name,
            artwork: song.attributes.artwork,
        )
        album = CatalogAlbum(id: "", type: "albums", href: nil, attributes: attrs, relationships: nil)
        pendingSongID = song.id
        self.environment = environment
        apiClient = environment.apiClient
        highlightSongIDs = [song.id]
        super.init(tableStyle: .grouped)
    }

    /// Immediate-navigation initializer: pushes the controller right away with
    /// whatever metadata is available, then resolves the full album lazily.
    convenience init(songID: String, albumID: String?, albumName: String, artistName: String, environment: AppEnvironment) {
        if let albumID, albumID.isKnownAlbumID {
            let stub = CatalogAlbum(
                id: albumID,
                type: "albums",
                href: nil,
                attributes: CatalogAlbumAttributes(artistName: artistName, name: albumName),
                relationships: nil,
            )
            self.init(album: stub, environment: environment, highlightSongs: [songID])
        } else {
            let stubSong = CatalogSong(
                id: songID,
                type: "songs",
                href: nil,
                attributes: CatalogSongAttributes(name: albumName, artistName: artistName, albumName: albumName),
                relationships: nil,
            )
            self.init(song: stubSong, environment: environment)
        }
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
        loadTracks()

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
            self?.reconfigureTrackCells()
        }
    }

    @MainActor deinit {
        NotificationCenter.default.removeObserver(self, name: .libraryDidSync, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshDownloadStateUI()
    }

    @objc private func handleLibraryDidSync() {
        refreshDownloadStateUI()
    }

    func refreshDownloadStateUI() {
        LibraryUI.reconfigureAllItems(in: dataSource)
        refreshNavBarMenu()
        refreshLocalStorageSize()
    }

    private func refreshLocalStorageSize() {
        localStorageReadToken += 1
        let token = localStorageReadToken
        let trackIDs = Set(tracks.map(\.id))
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
        navigationItem.rightBarButtonItem?.isEnabled = !isLoadingTracks
    }

    func refreshNavBarMenu() {
        navigationItem.rightBarButtonItem?.menu = buildAddMenu()
        navigationItem.rightBarButtonItem?.isEnabled = !isLoadingTracks
    }

    // MARK: - Table View

    private func configureTableView() {
        tableView.delegate = self
        tableView.register(AlbumHeaderCell.self, forCellReuseIdentifier: AlbumHeaderCell.reuseID)
        tableView.register(AlbumTrackCell.self, forCellReuseIdentifier: AlbumTrackCell.reuseID)
        tableView.register(
            AlbumTrackSkeletonCell.self, forCellReuseIdentifier: AlbumTrackSkeletonCell.reuseID,
        )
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
        let totalMillis = tracks.compactMap(\.attributes.durationInMillis).reduce(0, +)
        let trackCount = attrs.trackCount ?? tracks.count
        if trackCount > 0, totalMillis > 0 {
            let minutes = totalMillis / 1000 / 60
            detailParts.append(String(localized: "\(trackCount) songs, \(minutes) minutes"))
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
                let artwork = album.attributes.artwork ?? tracks.lazy.compactMap(\.attributes.artwork).first
                let artworkURL = environment.apiClient.mediaURL(from: artwork?.url, width: 600, height: 600)
                cell.configure(album: album, artworkURL: artworkURL)
                cell.setButtonsEnabled(!isLoadingTracks)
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

            case let .track(_, id, number):
                guard
                    let cell = tableView.dequeueReusableCell(
                        withIdentifier: AlbumTrackCell.reuseID, for: indexPath,
                    ) as? AlbumTrackCell
                else {
                    return UITableViewCell()
                }
                if let track = tracksByID[id] {
                    let highlighted = highlightSongIDs.contains(id)
                    let downloaded = environment.downloadStore.isDownloaded(trackID: id)
                    let nowPlayingID = environment.playbackController.latestSnapshot.currentTrack?.id
                    cell.configure(
                        number: number,
                        song: track,
                        isHighlighted: highlighted,
                        isDownloaded: downloaded,
                        isPlaying: id == nowPlayingID,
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
        applySnapshot()
    }

    private func applySnapshot() {
        var snapshot = NSDiffableDataSourceSnapshot<AlbumSection, AlbumItem>()

        snapshot.appendSections([.header])
        snapshot.appendItems([.header], toSection: .header)

        snapshot.appendSections([.tracks])
        if isLoadingTracks {
            let count = 64
            snapshot.appendItems((0 ..< count).map { AlbumItem.skeleton(index: $0) }, toSection: .tracks)
        } else {
            let trackItems: [AlbumItem] = tracks.enumerated().map { index, track in
                let num = track.attributes.trackNumber ?? (index + 1)
                return AlbumItem.track(position: index, id: track.id, number: num)
            }
            snapshot.appendItems(trackItems, toSection: .tracks)
        }

        if !isLoadingTracks {
            snapshot.appendSections([.footer])
            snapshot.appendItems([.footer], toSection: .footer)
        }

        let animate = hasAppliedInitialData && !isLoadingTracks
        dataSource.apply(snapshot, animatingDifferences: animate)
        if !isLoadingTracks {
            hasAppliedInitialData = true
            navigationItem.rightBarButtonItem?.isEnabled = true
        }
    }

    func reloadHeader() {
        guard var snapshot = dataSource?.snapshot() else { return }
        snapshot.reconfigureItems([.header])
        dataSource.apply(snapshot, animatingDifferences: hasAppliedInitialData)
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

    // MARK: - Load Tracks

    private func setTracks(_ newTracks: [CatalogSong]) {
        tracks = newTracks
        var duplicateTrackIDs = Set<String>()
        tracksByID = newTracks.reduce(into: [:]) { result, track in
            if result.updateValue(track, forKey: track.id) != nil {
                duplicateTrackIDs.insert(track.id)
            }
        }
        if !duplicateTrackIDs.isEmpty {
            AppLog.warning(self, "Album tracks contain duplicate identifiers count=\(duplicateTrackIDs.count) albumID=\(album.id)")
        }
        refreshNavBarMenu()
        reloadHeader()
        refreshLocalStorageSize()
    }

    private func loadTracks() {
        let existingTracks = album.relationships?.tracks?.data
        let hasExistingTracks = existingTracks?.isEmpty == false

        if let existingTracks, hasExistingTracks {
            isLoadingTracks = false
            setTracks(existingTracks)
            applySnapshot()
            scrollToHighlightedSongIfNeeded()
        }

        guard album.id.isKnownAlbumID || pendingSongID != nil else { return }

        Task { [weak self] in
            guard let self else { return }
            @MainActor func finishLoadingWithoutTracks() {
                guard !hasExistingTracks else { return }
                isLoadingTracks = false
                applySnapshot()
            }

            if let songID = pendingSongID {
                do {
                    guard let fullSong = try await apiClient.song(id: songID),
                          let resolvedAlbum = fullSong.relationships?.albums?.data.first
                    else {
                        AppLog.warning(self, "loadTracks resolveSong failed songID=\(songID)")
                        finishLoadingWithoutTracks()
                        return
                    }
                    album = resolvedAlbum
                    title = album.attributes.name
                    reloadHeader()
                } catch {
                    finishLoadingWithoutTracks()
                    AppLog.error(self, "Failed to resolve album from song: \(error.localizedDescription)")
                    return
                }
            }

            do {
                guard let full = try await apiClient.album(id: album.id),
                      let trackData = full.relationships?.tracks?.data
                else {
                    AppLog.warning(self, "loadTracks fetchAlbum empty albumID=\(album.id)")
                    finishLoadingWithoutTracks()
                    return
                }
                album = full
                reloadHeader()
                if !hasExistingTracks {
                    isLoadingTracks = false
                    setTracks(trackData)
                    applySnapshot()
                    scrollToHighlightedSongIfNeeded()
                }
            } catch {
                finishLoadingWithoutTracks()
                AppLog.error(self, "Failed to load album tracks: \(error.localizedDescription)")
            }
        }
    }

    private func scrollToHighlightedSongIfNeeded() {
        guard !highlightSongIDs.isEmpty else { return }
        let snapshot = dataSource.snapshot()
        for item in snapshot.itemIdentifiers(inSection: .tracks) {
            guard case let .track(_, id, _) = item, highlightSongIDs.contains(id),
                  let indexPath = dataSource.indexPath(for: item)
            else { continue }
            Interface.springAnimate {
                self.tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
            }
            return
        }
    }
}
