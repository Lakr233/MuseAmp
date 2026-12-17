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

    init(environment: AppEnvironment) {
        super.init(
            environment: environment,
            configuration: Configuration(
                emptyIcon: "square.stack.fill",
                emptyTitle: String(localized: "No Albums Yet"),
                emptySubtitle: String(localized: "Albums you save will appear here"),
                estimatedRowHeight: 76,
                menuPlace: MenuPlace(.albums),
                menuPage: .albums,
                observesLibraryNotifications: true,
                observesCleanSongTitle: true,
            ),
        )
        title = String(localized: "Library")
        // An album deleted from its menu or swipe leaves the list at once.
        menus.onLibraryChange = { [weak self] in
            self?.reloadAlbums()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func configureTableCells() {
        tableView.register(AmMediaCell.self, forCellReuseIdentifier: AmMediaCell.reuseID)
    }

    override func dequeueCell(for tableView: UITableView, at indexPath: IndexPath, item: LibraryListItem) -> UITableViewCell {
        switch item {
        case let .primary(albumID):
            let cell = tableView.dequeueReusableCell(withIdentifier: AmMediaCell.reuseID, for: indexPath) as! AmMediaCell
            // The row's menu for VoiceOver, Switch Control and Voice
            // Control (review-p3 M3).
            menus.applyAccessibilityActions(to: cell, for: albumsByID[albumID].map { MenuSubject.album(AlbumRef($0)) })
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
        }
    }

    override func reloadContent(animatingDifferences: Bool?) {
        guard albumsNeedReload else { return }
        reloadAlbums(animatingDifferences: animatingDifferences)
    }

    override func menuSelection(for identifiers: [String]) -> MenuSelection? {
        .albums(identifiers.compactMap { albumsByID[$0] }.map(AlbumRef.init))
    }

    override var menuSortOptions: [MenuSortOption] {
        SortOption.allCases.map(\.menuSortOption)
    }

    override var menuSortOptionID: String? {
        sortOption.rawValue
    }

    override func applySortOption(id: String) {
        guard let option = SortOption(rawValue: id) else { return }
        sortAlbums(by: option)
    }

    /// Play in the "…" plays every album (plan §5), read off the main
    /// thread in one query.
    override func listSongs() async -> [SongRef] {
        let ids = albums.map(\.albumID)
        do {
            return try await environment.databaseManager.read { manager in
                try ids.flatMap { try manager.tracks(inAlbumID: $0) }
            }.map(SongRef.init)
        } catch {
            AppLog.error("SongLibraryViewController", "listSongs failed count=\(ids.count) error=\(error)")
            return []
        }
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

    override func dragSubject(for item: LibraryListItem) -> MenuSubject? {
        albumsByID[item.identifier].map { .album(AlbumRef($0)) }
    }

    /// Albums come from the songs' tags: nothing goes on an album row.
    /// Files dropped on the list are imported.
    override func dropTarget(for item: LibraryListItem?) -> MenuDropTarget {
        item == nil ? .library : .refusing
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

        applyAlbumsSnapshot(
            isNewOrder: isNewOrder,
            animatingDifferences: animatingDifferences,
            reconfiguring: changedAlbumIDs,
        )
    }

    func applyAlbumsSnapshot(
        isNewOrder: Bool = false,
        animatingDifferences: Bool? = nil,
        reconfiguring: [LibraryListItem] = [],
    ) {
        applyListSnapshot(
            items: albums.map { .primary($0.id) },
            letterSections: letterSections,
            isNewOrder: isNewOrder,
            reconfiguring: reconfiguring,
            animatingDifferences: animatingDifferences,
        )
    }
}

nonisolated extension LibraryAlbumSortOption: LibrarySortOptionDisplayable {
    /// Sort By's choices drop the "Sort by" prefix (plan §3).
    var title: String {
        switch self {
        case .album: String(localized: "Album")
        case .artist: String(localized: "Artist")
        case .recentlyAdded: String(localized: "Recently Added")
        case .recentlyPlayed: String(localized: "Recently Played")
        case .trackCount: String(localized: "Track Count")
        case .duration: String(localized: "Duration")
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
