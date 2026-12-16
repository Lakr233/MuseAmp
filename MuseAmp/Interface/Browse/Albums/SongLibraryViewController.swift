//
//  SongLibraryViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

final class SongLibraryViewController: LibraryListViewController {
    typealias SortOption = LibraryAlbumSortOption

    var albums: [AlbumGroup] = []
    var albumsByID: [String: AlbumGroup] = [:]
    /// The letters of `albums`, in the current order.
    private var letterSections: [LibraryIndexSection] = []
    var filteredTracks: [AudioTrackRecord] = []
    var tracksByID: [String: AudioTrackRecord] = [:]
    var sortOption: SortOption = AppPreferences.storedSortOption(
        forKey: AppPreferences.libraryAlbumSortOptionKey,
        defaultValue: .album,
    )
    /// Bumped by every load, so an older read never overwrites a newer one.
    private var albumsLoadToken = 0
    /// Set when the library changed while the list was off screen (or a
    /// read failed); the next appearance reloads.
    private var albumsNeedReload = true
    /// The order of the rows on screen; nil before the first read.
    private var shownSortOption: SortOption?

    lazy var importPresenter = AudioImportPresenter(
        viewController: self,
        importer: environment.audioFileImporter,
    )
    lazy var importButton = UIBarButtonItem(
        image: UIImage(systemName: "plus"),
        primaryAction: UIAction { [weak self] _ in
            self?.importPresenter.presentPicker()
        },
    )

    init(environment: AppEnvironment) {
        super.init(
            environment: environment,
            configuration: Configuration(
                emptyIcon: "square.stack.fill",
                emptyTitle: String(localized: "No Albums Yet"),
                emptySubtitle: String(localized: "Albums you save will appear here"),
                searchPlaceholder: String(localized: "Search Local Library"),
                estimatedRowHeight: 76,
                menuAccessibilityLabel: String(localized: "Library Actions"),
                observesLibraryNotifications: true,
                observesCleanSongTitle: true,
            ),
        )
        title = String(localized: "Library")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func configureTableCells() {
        tableView.register(AmMediaCell.self, forCellReuseIdentifier: AmMediaCell.reuseID)
        tableView.register(AmSongCell.self, forCellReuseIdentifier: AmSongCell.reuseID)
    }

    override func dequeueCell(for tableView: UITableView, at indexPath: IndexPath, item: LibraryListItem) -> UITableViewCell {
        switch item {
        case let .primary(albumID):
            let cell = tableView.dequeueReusableCell(withIdentifier: AmMediaCell.reuseID, for: indexPath) as! AmMediaCell
            guard let album = albumsByID[albumID] else { return cell }
            let artworkTrackID = album.artworkTrackID ?? album.albumID
            cell.configure(
                content: MediaRowContent(
                    title: album.albumTitle,
                    subtitle: albumSubtitle(for: album),
                    placeholderIcon: "square.stack.fill",
                ),
                showsDisclosureIndicator: !showsLetterIndex,
            )
            cell.loadArtwork(url: environment.paths.cachedArtworkURL(for: artworkTrackID))
            return cell

        case let .searchResult(trackID):
            let cell = tableView.dequeueReusableCell(withIdentifier: AmSongCell.reuseID, for: indexPath) as! AmSongCell
            guard let track = tracksByID[trackID] else { return cell }
            cell.configure(content: SongRowContent(
                audioTrack: track,
                artworkURL: environment.paths.cachedArtworkURL(for: track.trackID),
            ))
            cell.applySearchHighlight(
                title: track.title.sanitizedTrackTitle,
                subtitle: [track.artistName, track.albumTitle].joinedForDisplay,
                query: currentQuery,
                subtitleColor: .secondaryLabel,
            )
            return cell
        }
    }

    override func reloadContent(animatingDifferences: Bool?) {
        guard albumsNeedReload else { return }
        reloadAlbums(animatingDifferences: animatingDifferences)
    }

    override func handleSearchQueryChange(_ query: String, debounce: Bool, animatingDifferences: Bool?) {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            cancelSearchTasks()
            currentQuery = ""
            filteredTracks = []
            tracksByID = [:]
            applyAlbumsSnapshot(animatingDifferences: animatingDifferences)
            return
        }

        let db = environment.libraryDatabase
        scheduleSearch(
            query: query,
            debounce: debounce,
            perform: {
                do {
                    return try db.searchTracks(query: query)
                } catch {
                    AppLog.error("SongLibraryViewController", "searchTracks failed: \(error)")
                    return []
                }
            },
            apply: { [weak self] results in
                guard let self else { return }
                filteredTracks = results
                tracksByID = Dictionary(uniqueKeysWithValues: results.map { ($0.trackID, $0) })
                applyListSnapshot(
                    section: .searchResults,
                    items: results.map { .searchResult($0.trackID) },
                    animatingDifferences: animatingDifferences,
                )
            },
        )
    }

    override func makePrimaryMenu() -> UIMenu {
        buildLibraryMenu()
    }

    override func makeEditingMenu() -> UIMenu {
        buildEditingMenu()
    }

    override func trailingNavigationBarButtons() -> [UIBarButtonItem] {
        [importButton]
    }

    override func didSelectItem(_ item: LibraryListItem) {
        handleDidSelectItem(item)
    }

    override func trailingSwipeActions(for item: LibraryListItem) -> UISwipeActionsConfiguration? {
        buildTrailingSwipeActions(for: item)
    }

    override func contextMenuConfiguration(for item: LibraryListItem, at indexPath: IndexPath) -> UIContextMenuConfiguration? {
        buildContextMenuConfiguration(for: item, at: indexPath)
    }

    override func libraryDidSync() {
        guard viewIfLoaded?.window != nil else {
            albumsNeedReload = true
            return
        }
        reloadAlbums()
    }

    override func playHistoryDidChange() {
        guard sortOption == .recentlyPlayed else { return }
        reloadAlbums()
    }

    override func artworkDidUpdate(trackIDs: Set<String>) {
        reconfigureItemsMatching { item in
            switch item {
            case let .primary(albumID):
                guard let artworkTrackID = albumsByID[albumID]?.artworkTrackID else { return false }
                return trackIDs.contains(artworkTrackID)
            case let .searchResult(trackID):
                return trackIDs.contains(trackID)
            }
        }
    }

    /// Reads the albums, in the kit's order for the sort option, off the
    /// main thread. A failed read keeps the list on screen instead of
    /// showing an empty library.
    func reloadAlbums(animatingDifferences: Bool? = nil) {
        albumsNeedReload = false
        albumsLoadToken += 1
        let token = albumsLoadToken
        let loadSort = sortOption
        let lastPlayed = loadSort == .recentlyPlayed ? environment.playHistoryStore.albumLastPlayedDates() : [:]
        let databaseManager = environment.databaseManager
        Task { [weak self] in
            let loaded: LibraryList<AlbumGroup>
            do {
                loaded = try await databaseManager.read { manager in
                    try LibrarySortOrder.loadAlbums(from: manager, by: loadSort, albumLastPlayedDates: lastPlayed)
                }
            } catch {
                AppLog.error("SongLibraryViewController", "reloadAlbums failed, keeping the current list: \(error)")
                self?.albumsNeedReload = true
                return
            }
            guard let self, token == albumsLoadToken else { return }
            applyLoadedAlbums(loaded, sortedBy: loadSort, animatingDifferences: animatingDifferences)
        }
    }

    private func applyLoadedAlbums(
        _ loaded: LibraryList<AlbumGroup>,
        sortedBy loadSort: LibraryAlbumSortOption,
        animatingDifferences: Bool?,
    ) {
        // The sort changed while reading: read again in the new order.
        guard loadSort == sortOption else {
            reloadAlbums(animatingDifferences: animatingDifferences)
            return
        }
        let isNewOrder = shownSortOption != nil && shownSortOption != loadSort
        shownSortOption = loadSort
        let previousAlbumsByID = albumsByID
        albums = loaded.rows
        letterSections = loaded.sections
        albumsByID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Album IDs stay the same when an album's details change (a new
        // album artist, title or track count), so those rows are reconfigured.
        let changedAlbumIDs = albums.compactMap { album -> LibraryListItem? in
            guard let previous = previousAlbumsByID[album.id], previous != album else { return nil }
            return .primary(album.id)
        }

        if isSearchActive {
            handleSearchQueryChange(currentQuery, debounce: false, animatingDifferences: animatingDifferences)
        } else {
            applyAlbumsSnapshot(
                isNewOrder: isNewOrder,
                animatingDifferences: animatingDifferences,
                reconfiguring: changedAlbumIDs,
            )
        }
    }

    func applyAlbumsSnapshot(
        isNewOrder: Bool = false,
        animatingDifferences: Bool? = nil,
        reconfiguring: [LibraryListItem] = [],
    ) {
        applyListSnapshot(
            section: .items,
            items: albums.map { .primary($0.id) },
            letterSections: letterSections,
            isNewOrder: isNewOrder,
            reconfiguring: reconfiguring,
            animatingDifferences: animatingDifferences,
        )
    }

    func localTracks(inAlbumID albumID: String, context: String) -> [AudioTrackRecord] {
        LibraryUI.localTracks(
            inAlbumID: albumID,
            databaseManager: environment.databaseManager,
            caller: self,
            context: context,
        )
    }
}

nonisolated extension LibraryAlbumSortOption: LibrarySortOptionDisplayable {
    var title: String {
        switch self {
        case .album: String(localized: "Sort by Album")
        case .artist: String(localized: "Sort by Artist")
        case .recentlyAdded: String(localized: "Sort by Recently Added")
        case .recentlyPlayed: String(localized: "Sort by Recently Played")
        case .trackCount: String(localized: "Sort by Track Count")
        case .duration: String(localized: "Sort by Duration")
        }
    }

    var imageName: String {
        switch self {
        case .album: "rectangle.stack"
        case .artist: "person"
        case .recentlyAdded: "clock"
        case .recentlyPlayed: "clock.arrow.circlepath"
        case .trackCount: "number"
        case .duration: "timer"
        }
    }
}
