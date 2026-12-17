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
                estimatedRowHeight: 64,
                menuPlace: MenuPlace(.songs(artistKey: artist?.key)),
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
            navigationItem.largeTitleDisplayMode = .never
        }
        menus.onLibraryChange = { [weak self] in
            self?.reloadTracks()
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
        menus.applyAccessibilityActions(to: cell, for: .song(SongRef(song)), playContext: shownSongs)
        return cell
    }

    override func reloadContent(animatingDifferences: Bool?) {
        guard tracksNeedReload else { return }
        reloadTracks(animatingDifferences: animatingDifferences)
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
        guard let song = song(for: item) else { return nil }
        return menus.trailingSwipe(.song(SongRef(song)))
    }

    override func contextMenuConfiguration(for item: LibraryListItem, at _: IndexPath) -> UIContextMenuConfiguration? {
        guard let song = song(for: item) else { return nil }
        return menus.contextMenu(.song(SongRef(song)), rowKey: item.identifier, playContext: shownSongs)
    }

    override func dragSubject(for item: LibraryListItem) -> MenuSubject? {
        song(for: item).map { .song(SongRef($0)) }
    }

    /// The list Play plays a song in, read when it is tapped.
    var shownSongs: @MainActor () -> [SongRef] {
        { [weak self] in self?.allSongs.map(SongRef.init) ?? [] }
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
        songsByID[item.identifier]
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

        applySongsSnapshot(isNewOrder: isNewOrder, animatingDifferences: animatingDifferences)
    }

    func applySongsSnapshot(isNewOrder: Bool = false, animatingDifferences: Bool? = nil) {
        applyListSnapshot(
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
        allSongs.map { $0.playbackTrack(paths: environment.paths) }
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
