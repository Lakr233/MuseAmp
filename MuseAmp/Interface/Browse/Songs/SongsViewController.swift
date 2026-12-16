//
//  SongsViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

final class SongsViewController: LibraryListViewController {
    typealias SongSortOption = LibrarySongSortOption

    /// Set when the list shows one artist's songs (Show All on the artist
    /// page). It starts from the general sort order but does not store its
    /// own.
    let artist: ArtistReference?
    var allSongs: [LibrarySongRow] = []
    /// The letters of `allSongs`, in the current order.
    private var letterSections: [LibraryIndexSection] = []
    var songsByID: [String: LibrarySongRow] = [:]
    var filteredSongs: [LibrarySongRow] = []
    var searchSongsByID: [String: LibrarySongRow] = [:]
    var sortOption: SongSortOption = AppPreferences.storedSortOption(
        forKey: AppPreferences.songsSortOptionKey,
        defaultValue: .title,
    )
    /// Bumped by every load, so an older read never overwrites a newer one.
    private var tracksLoadToken = 0
    /// Set when the library changed while the list was off screen (or a
    /// read failed); the next appearance reloads.
    private var tracksNeedReload = true
    /// The order of the rows on screen; nil before the first read.
    private var shownSortOption: SongSortOption?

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

    init(environment: AppEnvironment, artist: ArtistReference? = nil) {
        self.artist = artist
        super.init(
            environment: environment,
            configuration: Configuration(
                emptyIcon: "music.note",
                emptyTitle: String(localized: "No Songs Yet"),
                emptySubtitle: String(localized: "Songs you save will appear here"),
                searchPlaceholder: String(localized: "Search Local Songs"),
                estimatedRowHeight: 64,
                observesLibraryNotifications: true,
                observesCleanSongTitle: true,
            ),
        )
        title = String(localized: "Songs")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if artist != nil {
            navigationItem.searchController = nil
            navigationItem.largeTitleDisplayMode = .never
        }
    }

    override func configureTableCells() {
        tableView.register(AmSongCell.self, forCellReuseIdentifier: AmSongCell.reuseID)
    }

    override func dequeueCell(for tableView: UITableView, at indexPath: IndexPath, item: LibraryListItem) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: AmSongCell.reuseID, for: indexPath) as! AmSongCell
        guard let song = song(for: item) else { return cell }
        cell.configure(content: SongRowContent(
            song: song,
            artworkURL: environment.paths.cachedArtworkURL(for: song.trackID),
            pageArtistKey: artist?.key,
        ))
        return cell
    }

    override func reloadContent(animatingDifferences: Bool?) {
        guard tracksNeedReload else { return }
        reloadTracks(animatingDifferences: animatingDifferences)
    }

    override func handleSearchQueryChange(_ query: String, debounce: Bool, animatingDifferences: Bool?) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            cancelSearchTasks()
            currentQuery = ""
            filteredSongs = []
            searchSongsByID = [:]
            applySongsSnapshot(animatingDifferences: animatingDifferences)
            return
        }

        let db = environment.libraryDatabase
        scheduleSearch(
            query: query,
            debounce: debounce,
            perform: {
                do {
                    return try db.searchTracks(query: trimmed).map(LibrarySongRow.init)
                } catch {
                    AppLog.error("SongsViewController", "searchTracks failed: \(error)")
                    return nil
                }
            },
            apply: { [weak self] results in
                guard let self else { return }
                filteredSongs = results
                searchSongsByID = Dictionary(results.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
                applyListSnapshot(
                    section: .searchResults,
                    items: results.map { .searchResult($0.trackID) },
                    animatingDifferences: animatingDifferences,
                )
            },
        )
    }

    override func makePrimaryMenu() -> UIMenu {
        buildSongsMenu()
    }

    override func makeEditingMenu() -> UIMenu {
        buildEditingMenu()
    }

    override func trailingNavigationBarButtons() -> [UIBarButtonItem] {
        artist == nil ? [importButton] : []
    }

    override func didSelectItem(_ item: LibraryListItem) {
        guard let song = song(for: item) else { return }
        Task { await playSong(song) }
    }

    override func trailingSwipeActions(for item: LibraryListItem) -> UISwipeActionsConfiguration? {
        buildTrailingSwipeActions(for: item)
    }

    override func contextMenuConfiguration(for item: LibraryListItem, at indexPath: IndexPath) -> UIContextMenuConfiguration? {
        guard let song = song(for: item) else { return nil }
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.buildContextMenu(for: song)
        }
    }

    override func libraryDidSync() {
        guard viewIfLoaded?.window != nil else {
            tracksNeedReload = true
            return
        }
        reloadTracks()
    }

    override func playHistoryDidChange() {
        guard sortOption == .recentlyPlayed else { return }
        reloadTracks()
    }

    override func artworkDidUpdate(trackIDs: Set<String>) {
        reconfigureItemsMatching { trackIDs.contains($0.identifier) }
    }

    func song(for item: LibraryListItem) -> LibrarySongRow? {
        switch item {
        case let .primary(trackID): songsByID[trackID]
        case let .searchResult(trackID): searchSongsByID[trackID] ?? songsByID[trackID]
        }
    }

    /// Reads the songs, in the kit's order for the sort option, off the
    /// main thread. A failed read keeps the list on screen instead of
    /// showing an empty library.
    func reloadTracks(animatingDifferences: Bool? = nil) {
        tracksNeedReload = false
        tracksLoadToken += 1
        let token = tracksLoadToken
        let loadSort = sortOption
        let lastPlayed = loadSort == .recentlyPlayed ? environment.playHistoryStore.trackLastPlayedDates() : [:]
        let scope: LibrarySongScope = artist.map { .artist(key: $0.key) } ?? .all
        let databaseManager = environment.databaseManager
        Task { [weak self] in
            let loaded: LibraryList<LibrarySongRow>
            do {
                loaded = try await databaseManager.read { manager in
                    try LibrarySortOrder.loadSongs(
                        from: manager,
                        by: loadSort,
                        scope: scope,
                        trackLastPlayedDates: lastPlayed,
                    )
                }
            } catch {
                AppLog.error("SongsViewController", "reloadTracks failed, keeping the current list: \(error)")
                self?.tracksNeedReload = true
                return
            }
            guard let self, token == tracksLoadToken else { return }
            applyLoadedTracks(loaded, sortedBy: loadSort, animatingDifferences: animatingDifferences)
        }
    }

    private func applyLoadedTracks(
        _ loaded: LibraryList<LibrarySongRow>,
        sortedBy loadSort: SongSortOption,
        animatingDifferences: Bool?,
    ) {
        // The sort changed while reading: read again in the new order.
        guard loadSort == sortOption else {
            reloadTracks(animatingDifferences: animatingDifferences)
            return
        }
        let isNewOrder = shownSortOption != nil && shownSortOption != loadSort
        shownSortOption = loadSort
        allSongs = loaded.rows
        letterSections = loaded.sections
        songsByID = Dictionary(allSongs.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })

        if isSearchActive {
            handleSearchQueryChange(currentQuery, debounce: false, animatingDifferences: animatingDifferences)
        } else {
            applySongsSnapshot(isNewOrder: isNewOrder, animatingDifferences: animatingDifferences)
        }
    }

    func applySongsSnapshot(isNewOrder: Bool = false, animatingDifferences: Bool? = nil) {
        applyListSnapshot(
            section: .items,
            items: allSongs.map { .primary($0.trackID) },
            letterSections: letterSections,
            isNewOrder: isNewOrder,
            animatingDifferences: animatingDifferences,
        )
    }

    func sortTracks(by option: SongSortOption) {
        sortOption = option
        if artist == nil {
            AppPreferences.setStoredSortOption(option, forKey: AppPreferences.songsSortOptionKey)
        }
        reloadTracks()
        updateNavigationItems()
    }

    func buildSongsMenu() -> UIMenu {
        var sections: [UIMenuElement] = []

        let playbackActions = menus.playback.listPrimaryActions(
            tracksProvider: { [weak self] in self?.visiblePlaybackTracks() ?? [] },
            sourceProvider: { .library },
        )
        if let playbackSection = MenuSectionProvider.inline(playbackActions) {
            sections.append(playbackSection)
        }

        sections.append(buildSortMenu())

        if let manageSection = MenuSectionProvider.inline([makeSelectAction()]) {
            sections.append(manageSection)
        }

        return UIMenu(children: sections)
    }

    func buildSortMenu() -> UIMenu {
        LibraryUI.makeSortMenu(selected: sortOption, inline: true) { [weak self] option in
            self?.sortTracks(by: option)
        }
    }

    func visiblePlaybackTracks() -> [PlaybackTrack] {
        let songs = isSearchActive ? filteredSongs : allSongs
        return songs.map { $0.playbackTrack(paths: environment.paths) }
    }
}

nonisolated extension LibrarySongSortOption: LibrarySortOptionDisplayable {
    var title: String {
        switch self {
        case .title: String(localized: "Sort by Title")
        case .artist: String(localized: "Sort by Artist")
        case .album: String(localized: "Sort by Album")
        case .recentlyAdded: String(localized: "Sort by Recently Added")
        case .recentlyPlayed: String(localized: "Sort by Recently Played")
        case .duration: String(localized: "Sort by Duration")
        }
    }

    var imageName: String {
        switch self {
        case .title: "textformat"
        case .artist: "person"
        case .album: "square.stack"
        case .recentlyAdded: "clock"
        case .recentlyPlayed: "clock.arrow.circlepath"
        case .duration: "timer"
        }
    }
}
