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

    var allTracks: [AudioTrackRecord] = []
    var tracksByID: [String: AudioTrackRecord] = [:]
    var filteredTracks: [AudioTrackRecord] = []
    var searchTracksByID: [String: AudioTrackRecord] = [:]
    var sortOption: SongSortOption = AppPreferences.storedSortOption(
        forKey: AppPreferences.songsSortOptionKey,
        defaultValue: .title,
    )
    /// Bumped by every load, so an older read never overwrites a newer one.
    private var tracksLoadToken = 0
    /// Set when the library changed while the list was off screen (or a
    /// read failed); the next appearance reloads.
    private var tracksNeedReload = true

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

    override func configureTableCells() {
        tableView.register(AmSongCell.self, forCellReuseIdentifier: AmSongCell.reuseID)
    }

    override func dequeueCell(for tableView: UITableView, at indexPath: IndexPath, item: LibraryListItem) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: AmSongCell.reuseID, for: indexPath) as! AmSongCell
        guard let track = track(for: item) else { return cell }
        cell.configure(content: SongRowContent(
            audioTrack: track,
            artworkURL: environment.paths.cachedArtworkURL(for: track.trackID),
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
            filteredTracks = []
            searchTracksByID = [:]
            applySongsSnapshot(animatingDifferences: animatingDifferences)
            return
        }

        let db = environment.libraryDatabase
        scheduleSearch(
            query: query,
            debounce: debounce,
            perform: {
                do {
                    return try db.searchTracks(query: trimmed)
                } catch {
                    AppLog.error("SongsViewController", "searchTracks failed: \(error)")
                    return nil
                }
            },
            apply: { [weak self] results in
                guard let self else { return }
                filteredTracks = results
                searchTracksByID = Dictionary(uniqueKeysWithValues: results.map { ($0.trackID, $0) })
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
        [importButton]
    }

    override func didSelectItem(_ item: LibraryListItem) {
        guard let track = track(for: item) else { return }
        Task { await playTrack(track) }
    }

    override func trailingSwipeActions(for item: LibraryListItem) -> UISwipeActionsConfiguration? {
        buildTrailingSwipeActions(for: item)
    }

    override func contextMenuConfiguration(for item: LibraryListItem, at indexPath: IndexPath) -> UIContextMenuConfiguration? {
        guard let track = track(for: item) else { return nil }
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.buildContextMenu(for: track)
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

    func track(for item: LibraryListItem) -> AudioTrackRecord? {
        switch item {
        case let .primary(trackID): tracksByID[trackID]
        case let .searchResult(trackID): searchTracksByID[trackID] ?? tracksByID[trackID]
        }
    }

    /// Reads and sorts the songs off the main thread. A failed read keeps
    /// the list on screen instead of showing an empty library.
    func reloadTracks(animatingDifferences: Bool? = nil) {
        tracksNeedReload = false
        tracksLoadToken += 1
        let token = tracksLoadToken
        let loadSort = sortOption
        let lastPlayed = loadSort == .recentlyPlayed ? environment.playHistoryStore.trackLastPlayedDates() : [:]
        let databaseManager = environment.databaseManager
        Task { [weak self] in
            let loaded: [AudioTrackRecord]
            do {
                loaded = try await databaseManager.read { manager in
                    try LibrarySortOrder.sortedTracks(manager.allTracks(), by: loadSort, trackLastPlayedDates: lastPlayed)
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
        _ loaded: [AudioTrackRecord],
        sortedBy loadSort: SongSortOption,
        animatingDifferences: Bool?,
    ) {
        allTracks = loaded
        if loadSort != sortOption {
            applySort()
        }
        tracksByID = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.trackID, $0) })

        if isSearchActive {
            handleSearchQueryChange(currentQuery, debounce: false, animatingDifferences: animatingDifferences)
        } else {
            applySongsSnapshot(animatingDifferences: animatingDifferences)
        }
    }

    func applySongsSnapshot(animatingDifferences: Bool? = nil) {
        applyListSnapshot(
            section: .items,
            items: allTracks.map { .primary($0.trackID) },
            animatingDifferences: animatingDifferences,
        )
    }

    func applySort() {
        let lastPlayed = sortOption == .recentlyPlayed ? environment.playHistoryStore.trackLastPlayedDates() : [:]
        allTracks = LibrarySortOrder.sortedTracks(allTracks, by: sortOption, trackLastPlayedDates: lastPlayed)
    }

    func sortTracks(by option: SongSortOption) {
        sortOption = option
        AppPreferences.setStoredSortOption(option, forKey: AppPreferences.songsSortOptionKey)
        applySort()
        applySongsSnapshot()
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
        let tracks = isSearchActive ? filteredTracks : allTracks
        return tracks.map { $0.playbackTrack(paths: environment.paths) }
    }
}

nonisolated extension LibrarySongSortOption: LibrarySortOptionDisplayable {
    var title: String {
        switch self {
        case .title: String(localized: "Sort by Title")
        case .artist: String(localized: "Sort by Artist")
        case .album: String(localized: "Sort by Album")
        case .recentlyModified: String(localized: "Sort by Recently Modified")
        case .recentlyPlayed: String(localized: "Sort by Recently Played")
        case .duration: String(localized: "Sort by Duration")
        }
    }

    var imageName: String {
        switch self {
        case .title: "textformat"
        case .artist: "person"
        case .album: "square.stack"
        case .recentlyModified: "clock"
        case .recentlyPlayed: "clock.arrow.circlepath"
        case .duration: "timer"
        }
    }
}
