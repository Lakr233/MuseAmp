//
//  ArtistsViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

/// The Artists list (UI 3): album artists and main performers in the
/// library, by name with a letter index, by date added or by song count.
/// Guests and compilation labels get no row; Search and Go to Artist reach
/// them.
final class ArtistsViewController: LibraryListViewController {
    typealias SortOption = LibraryArtistSortOption

    private(set) var artists: [LibraryArtist] = []
    private(set) var artistsByKey: [String: LibraryArtist] = [:]
    private var letterSections: [LibraryIndexSection] = []
    var sortOption: SortOption = LibrarySortOrder.storedArtistSortOption
    private var shownSortOption: SortOption?
    private var loadToken = 0
    private var needsReload = true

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
                emptyIcon: ArtistMenuProvider.symbol,
                emptyTitle: String(localized: "No Artists Yet"),
                emptySubtitle: String(localized: "Artists appear here when you add music to your library."),
                searchPlaceholder: String(localized: "Search Local Library"),
                estimatedRowHeight: 60,
                menuAccessibilityLabel: String(localized: "Library Actions"),
                observesLibraryNotifications: true,
            ),
        )
        title = String(localized: "Artists")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Nothing to search or select here: Search finds artists, and there
        // is nothing to do with several artists at once.
        navigationItem.searchController = nil
        view.accessibilityIdentifier = "library.artists"
    }

    override func configureTableCells() {
        tableView.register(AmMediaCell.self, forCellReuseIdentifier: AmMediaCell.reuseID)
    }

    override func canEditRow(at _: IndexPath, item _: LibraryListItem) -> Bool? {
        false
    }

    override func dequeueCell(for tableView: UITableView, at indexPath: IndexPath, item: LibraryListItem) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: AmMediaCell.reuseID, for: indexPath) as! AmMediaCell
        guard let artist = artistsByKey[item.identifier] else { return cell }
        cell.configure(
            artist: ArtistRowContent(artist: artist),
            showsDisclosureIndicator: !showsLetterIndex,
            paths: environment.paths,
            apiClient: environment.apiClient,
        )
        return cell
    }

    override func reloadContent(animatingDifferences: Bool?) {
        guard needsReload else { return }
        reloadArtists(animatingDifferences: animatingDifferences)
    }

    override func makePrimaryMenu() -> UIMenu {
        LibraryUI.makeSortMenu(selected: sortOption) { [weak self] option in
            self?.sort(by: option)
        }
    }

    override func trailingNavigationBarButtons() -> [UIBarButtonItem] {
        [importButton]
    }

    override func didSelectItem(_ item: LibraryListItem) {
        guard let artist = artistsByKey[item.identifier] else { return }
        open(artist)
    }

    override func contextMenuConfiguration(for item: LibraryListItem, at indexPath: IndexPath) -> UIContextMenuConfiguration? {
        guard let artist = artistsByKey[item.identifier] else { return nil }
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.menu(for: artist)
        }
    }

    override func libraryDidSync() {
        guard viewIfLoaded?.window != nil else {
            needsReload = true
            return
        }
        reloadArtists()
    }

    override func artworkDidUpdate(trackIDs: Set<String>) {
        reconfigureItemsMatching { item in
            guard let trackID = artistsByKey[item.identifier]?.artworkTrackID else { return false }
            return trackIDs.contains(trackID)
        }
    }

    func open(_ artist: LibraryArtist) {
        menus.navigator.open(.artist(ArtistRowContent(artist: artist).reference))
    }

    func sort(by option: SortOption) {
        sortOption = option
        AppPreferences.setStoredSortOption(option, forKey: AppPreferences.artistsSortOptionKey)
        reloadArtists()
        updateNavigationItems()
    }

    /// Reads the artists off the main thread. A failed read keeps the list
    /// on screen instead of showing an empty library.
    func reloadArtists(animatingDifferences: Bool? = nil) {
        needsReload = false
        loadToken += 1
        let token = loadToken
        let loadSort = sortOption
        let databaseManager = environment.databaseManager
        Task { [weak self] in
            let loaded: LibraryList<LibraryArtist>
            do {
                loaded = try await databaseManager.read { try $0.artists(order: loadSort.browseOrder) }
            } catch {
                AppLog.error("ArtistsViewController", "reloadArtists failed, keeping the current list: \(error)")
                self?.needsReload = true
                return
            }
            guard let self, token == loadToken else { return }
            apply(loaded, sortedBy: loadSort, animatingDifferences: animatingDifferences)
        }
    }

    private func apply(_ loaded: LibraryList<LibraryArtist>, sortedBy loadSort: SortOption, animatingDifferences: Bool?) {
        guard loadSort == sortOption else {
            reloadArtists(animatingDifferences: animatingDifferences)
            return
        }
        let isNewOrder = shownSortOption != nil && shownSortOption != loadSort
        shownSortOption = loadSort
        let previous = artistsByKey
        artists = loaded.rows
        letterSections = loaded.sections
        artistsByKey = Dictionary(artists.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = artists.compactMap { artist -> LibraryListItem? in
            guard let old = previous[artist.key], old != artist else { return nil }
            return .primary(artist.key)
        }
        applyListSnapshot(
            section: .items,
            items: artists.map { .primary($0.key) },
            letterSections: letterSections,
            isNewOrder: isNewOrder,
            reconfiguring: changed,
            animatingDifferences: animatingDifferences,
        )
    }
}

nonisolated extension LibraryArtistSortOption: LibrarySortOptionDisplayable {
    var title: String {
        switch self {
        case .name: String(localized: "Sort by Name")
        case .recentlyAdded: String(localized: "Sort by Recently Added")
        case .songCount: String(localized: "Sort by Song Count")
        }
    }

    var imageName: String {
        switch self {
        case .name: "textformat"
        case .recentlyAdded: "clock"
        case .songCount: "number"
        }
    }
}
