//
//  PlaylistViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import Then
import UIKit

final class PlaylistViewController: LibraryListViewController {
    typealias SortOption = LibraryPlaylistSortOption

    private nonisolated struct SearchMatch: Sendable {
        let playlist: Playlist
        let matchingSongNames: [String]
    }

    var store: PlaylistStore {
        environment.playlistStore
    }

    var sortOption: SortOption = AppPreferences.storedSortOption(
        forKey: AppPreferences.playlistsSortOptionKey,
        defaultValue: .recentlyModified,
    )
    var sortedPlaylists: [Playlist] = []
    var playlistsByID: [UUID: Playlist] = [:]
    private var searchResultsByID: [UUID: SearchMatch] = [:]
    private nonisolated(unsafe) var playlistsDidChangeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var playlistArtworkObserver: NSObjectProtocol?

    lazy var playlistContextMenuProvider = PlaylistContextMenuProvider(
        playlistStore: store,
        viewController: self,
    )
    lazy var playlistTransferCoordinator: PlaylistTransferCoordinator = {
        let coordinator = PlaylistTransferCoordinator(viewController: self, environment: environment)
        coordinator.onImportCompleted = { [weak self] _ in
            self?.reloadPlaylists(animated: false)
        }
        return coordinator
    }()

    lazy var addButton = UIBarButtonItem(
        image: UIImage(systemName: "plus"),
        menu: UIMenu(children: [
            UIAction(
                title: String(localized: "Custom Playlist"),
                image: UIImage(systemName: "text.badge.plus"),
            ) { [weak self] _ in self?.createCustomPlaylist() },
            UIMenu(
                title: String(localized: "Random Playlist"),
                image: UIImage(systemName: "shuffle"),
                children: [16, 25, 36, 64].map { count in
                    UIAction(title: String(localized: "\(count) Songs")) { [weak self] _ in
                        self?.createRandomPlaylist(count: count)
                    }
                },
            ),
        ]),
    ).then {
        $0.accessibilityIdentifier = "playlist.add"
    }

    init(environment: AppEnvironment) {
        super.init(
            environment: environment,
            configuration: Configuration(
                emptyIcon: "music.note.list",
                emptyTitle: String(localized: "No Playlists Yet"),
                emptySubtitle: String(localized: "Tap + to create your first playlist"),
                searchPlaceholder: String(localized: "Search Local Playlists"),
                estimatedRowHeight: 72,
                menuAccessibilityLabel: String(localized: "Playlist Actions"),
            ),
        )
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    deinit {
        if let playlistsDidChangeObserver {
            NotificationCenter.default.removeObserver(playlistsDidChangeObserver)
        }
        if let playlistArtworkObserver {
            NotificationCenter.default.removeObserver(playlistArtworkObserver)
        }
    }

    override func viewDidLoad() {
        if title == nil {
            title = String(localized: "Playlist")
        }
        navigationController?.navigationBar.prefersLargeTitles = true
        super.viewDidLoad()

        playlistsDidChangeObserver = NotificationCenter.default.addObserver(
            forName: .playlistsDidChange,
            object: store,
            queue: .main,
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadPlaylists()
            }
        }
        playlistArtworkObserver = NotificationCenter.default.addObserver(
            forName: .playlistArtworkDidUpdate,
            object: store,
            queue: .main,
        ) { [weak self] notification in
            let playlistIDs = notification.userInfo?[AppNotificationUserInfoKey.playlistIDs] as? [UUID] ?? []
            MainActor.assumeIsolated {
                self?.playlistArtworkDidUpdate(playlistIDs: Set(playlistIDs.map(\.uuidString)))
            }
        }
    }

    private func playlistArtworkDidUpdate(playlistIDs: Set<String>) {
        reconfigureItemsMatching { playlistIDs.contains($0.identifier) }
    }

    override func configureTableCells() {
        tableView.register(PlaylistCell.self, forCellReuseIdentifier: PlaylistCell.reuseID)
        tableView.accessibilityIdentifier = "playlist.list"
        tableView.backgroundColor = .clear
        tableView.allowsSelectionDuringEditing = true
    }

    override func canEditRow(at _: IndexPath, item: LibraryListItem) -> Bool? {
        !isSearchActive && item.isPrimary
    }

    override func dequeueCell(for tableView: UITableView, at indexPath: IndexPath, item: LibraryListItem) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: PlaylistCell.reuseID, for: indexPath) as! PlaylistCell
        guard let id = UUID(uuidString: item.identifier) else { return cell }

        switch item {
        case .primary:
            guard let playlist = playlistsByID[id] else { return cell }
            cell.configure(
                with: playlist,
                subtitle: playlistSubtitle(for: playlist),
                apiClient: environment.apiClient,
                artworkCache: environment.playlistCoverArtworkCache,
                paths: environment.paths,
            )
            cell.accessibilityIdentifier = "playlist.item.\(indexPath.row)"

        case .searchResult:
            guard let result = searchResultsByID[id] else { return cell }
            cell.configureSearch(
                with: result.playlist,
                query: currentQuery,
                matchingSongNames: result.matchingSongNames,
                fallbackSubtitle: playlistSubtitle(for: result.playlist),
                apiClient: environment.apiClient,
                artworkCache: environment.playlistCoverArtworkCache,
                paths: environment.paths,
            )
        }
        return cell
    }

    override func reloadContent(animatingDifferences: Bool?) {
        reloadPlaylists(animated: animatingDifferences ?? true)
    }

    override func handleSearchQueryChange(_ query: String, debounce: Bool, animatingDifferences: Bool?) {
        let animated = animatingDifferences ?? true
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            cancelSearchTasks()
            currentQuery = ""
            searchResultsByID = [:]
            applyPlaylistsSnapshot(animated: animated)
            return
        }

        let playlists = store.playlists
        scheduleSearch(
            query: query,
            debounce: debounce,
            perform: {
                playlists.compactMap { playlist -> SearchMatch? in
                    let nameMatches = SearchTextMatcher.matches(playlist.name, query: query)
                    let matchingSongs = playlist.songs
                        .filter { SearchTextMatcher.matches($0.title, query: query) }
                        .map(\.title)
                    guard nameMatches || !matchingSongs.isEmpty else { return nil }
                    return SearchMatch(playlist: playlist, matchingSongNames: matchingSongs)
                }
            },
            apply: { [weak self] results in
                guard let self else { return }
                searchResultsByID = Dictionary(uniqueKeysWithValues: results.map { ($0.playlist.id, $0) })
                applyListSnapshot(
                    section: .searchResults,
                    items: results.map { .searchResult($0.playlist.id.uuidString) },
                    reconfigureExisting: true,
                    animatingDifferences: animated,
                )
            },
        )
    }

    override func makePrimaryMenu() -> UIMenu {
        buildPlaylistMenu()
    }

    override func makeEditingMenu() -> UIMenu {
        buildEditingMenu()
    }

    override func trailingNavigationBarButtons() -> [UIBarButtonItem] {
        [addButton]
    }

    override func didSelectItem(_ item: LibraryListItem) {
        guard let id = UUID(uuidString: item.identifier) else { return }
        openPlaylistDetail(for: id)
    }

    override func contextMenuConfiguration(for item: LibraryListItem, at indexPath: IndexPath) -> UIContextMenuConfiguration? {
        buildContextMenuConfiguration(for: item, at: indexPath)
    }

    override func willPerformPreviewAction(
        for configuration: UIContextMenuConfiguration,
        animator: any UIContextMenuInteractionCommitAnimating,
    ) {
        animator.addCompletion { [weak self] in
            guard let self else { return }
            if let detailViewController = animator.previewViewController as? PlaylistDetailViewController {
                navigationController?.pushViewController(detailViewController, animated: true)
                return
            }
            guard let indexPath = configuration.identifier as? IndexPath,
                  let item = dataSource.itemIdentifier(for: indexPath),
                  let playlistID = UUID(uuidString: item.identifier)
            else { return }
            openPlaylistDetail(for: playlistID)
        }
    }

    func reloadPlaylists(animated: Bool = true) {
        store.reload()
        playlistsByID = Dictionary(uniqueKeysWithValues: store.playlists.map { ($0.id, $0) })
        applySort()
        if isSearchActive {
            handleSearchQueryChange(currentQuery, debounce: false, animatingDifferences: animated)
        } else {
            applyPlaylistsSnapshot(animated: animated)
        }
        updateNavigationItems()
    }

    func applySort() {
        sortedPlaylists = LibrarySortOrder.sortedPlaylists(store.playlists, by: sortOption)
    }

    func applyPlaylistsSnapshot(animated: Bool) {
        applyListSnapshot(
            section: .items,
            items: sortedPlaylists.map { .primary($0.id.uuidString) },
            reconfigureExisting: true,
            animatingDifferences: animated,
        )
    }

    private func createCustomPlaylist() {
        CreatePlaylistAlertPresenter.present(on: self, store: store) { [weak self] _ in
            self?.reloadPlaylists()
        }
    }

    private func createRandomPlaylist(count: Int = 25) {
        let allTracks: [AudioTrackRecord]
        do {
            allTracks = try environment.libraryDatabase.allTracks()
        } catch {
            AppLog.error(self, "createRandomPlaylist failed to fetch tracks error=\(error)")
            return
        }
        guard !allTracks.isEmpty else {
            AppLog.warning(self, "createRandomPlaylist no tracks in library")
            return
        }

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyyMMdd"
        let playlist = store.createPlaylist(name: "Random \(dateFormatter.string(from: Date()))")
        for track in allTracks.shuffled().prefix(min(count, allTracks.count)) {
            _ = store.addSong(track.playlistEntry, to: playlist.id)
        }
        reloadPlaylists()
    }
}

nonisolated extension LibraryPlaylistSortOption: LibrarySortOptionDisplayable {
    var title: String {
        switch self {
        case .name: String(localized: "Sort by Name")
        case .trackCount: String(localized: "Sort by Track Count")
        case .duration: String(localized: "Sort by Duration")
        case .recentlyModified: String(localized: "Sort by Recently Modified")
        case .recentlyCreated: String(localized: "Sort by Recently Created")
        }
    }

    var imageName: String {
        switch self {
        case .name: "textformat.abc"
        case .trackCount: "number"
        case .duration: "timer"
        case .recentlyModified: "clock"
        case .recentlyCreated: "calendar"
        }
    }
}
