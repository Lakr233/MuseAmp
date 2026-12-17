//
//  ArtistsViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

/// The Artists list (UI 3): album artists and main performers in the
/// library, by name with a letter index. Guests and compilation labels get
/// no row; Search and Go to Artist reach them.
final class ArtistsViewController: LibraryListViewController {
    private(set) var artists: [LibraryArtist] = []
    private(set) var artistsByKey: [String: LibraryArtist] = [:]
    private var loadToken = 0
    private var needsReload = true

    init(environment: AppEnvironment) {
        super.init(
            environment: environment,
            configuration: Configuration(
                emptyIcon: ArtistMenuProvider.symbol,
                emptyTitle: String(localized: "No Artists Yet"),
                emptySubtitle: String(localized: "Artists will appear here when you add music to your library"),
                estimatedRowHeight: 60,
                menuPlace: MenuPlace(.artists),
                menuPage: .artists,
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
        view.accessibilityIdentifier = "library.artists"
    }

    override func configureTableCells() {
        tableView.register(AmMediaCell.self, forCellReuseIdentifier: AmMediaCell.reuseID)
    }

    override func dequeueCell(for tableView: UITableView, at indexPath: IndexPath, item: LibraryListItem) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: AmMediaCell.reuseID, for: indexPath) as! AmMediaCell
        // The row's menu for VoiceOver and Switch Control (review-p3 M3).
        menus.applyAccessibilityActions(
            to: cell,
            for: artistsByKey[item.identifier].map { MenuSubject.artist(ArtistRowContent(artist: $0).reference) },
        )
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

    /// Artists gets a Select mode (decision 5); it has no Sort By.
    override func menuSelection(for identifiers: [String]) -> MenuSelection? {
        .artists(identifiers.compactMap { artistsByKey[$0] }.map { ArtistRowContent(artist: $0).reference })
    }

    /// Play in the "…" plays every artist's songs, each in its page's
    /// order, a song two of them share once; read off the main thread.
    override func listSongs() async -> [SongRef] {
        let keys = artists.map(\.key)
        do {
            let rows = try await environment.databaseManager.read { manager in
                try keys.flatMap { try manager.artistPlaybackQueue(key: $0) }
            }
            var seen = Set<String>()
            return rows.filter { seen.insert($0.trackID).inserted }.map(SongRef.init)
        } catch {
            AppLog.error("ArtistsViewController", "listSongs failed count=\(keys.count) error=\(error)")
            return []
        }
    }

    override func didSelectItem(_ item: LibraryListItem) {
        guard let artist = artistsByKey[item.identifier] else { return }
        open(artist)
    }

    override func contextMenuConfiguration(for item: LibraryListItem, at _: IndexPath) -> UIContextMenuConfiguration? {
        guard let artist = artistsByKey[item.identifier] else { return nil }
        return menus.contextMenu(.artist(ArtistRowContent(artist: artist).reference), rowKey: item.identifier)
    }

    override func dragSubject(for item: LibraryListItem) -> MenuSubject? {
        artistsByKey[item.identifier].map { .artist(ArtistRowContent(artist: $0).reference) }
    }

    /// Artists come from the songs' tags: nothing goes on them.
    override func dropTarget(for _: LibraryListItem?) -> MenuDropTarget {
        .refusing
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

    /// Reads the artists off the main thread. A failed read keeps the list
    /// on screen instead of showing an empty library.
    func reloadArtists(animatingDifferences: Bool? = nil) {
        needsReload = false
        loadToken += 1
        let token = loadToken
        let databaseManager = environment.databaseManager
        Task { [weak self] in
            let loaded: LibraryList<LibraryArtist>
            do {
                loaded = try await databaseManager.read { try $0.artists() }
            } catch {
                AppLog.error("ArtistsViewController", "reloadArtists failed, keeping the current list: \(error)")
                self?.needsReload = true
                return
            }
            guard let self, token == loadToken else { return }
            apply(loaded, animatingDifferences: animatingDifferences)
        }
    }

    private func apply(_ loaded: LibraryList<LibraryArtist>, animatingDifferences: Bool?) {
        let previous = artistsByKey
        artists = loaded.rows
        artistsByKey = Dictionary(artists.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = artists.compactMap { artist -> LibraryListItem? in
            guard let old = previous[artist.key], old != artist else { return nil }
            return .primary(artist.key)
        }
        applyListSnapshot(
            items: artists.map { .primary($0.key) },
            letterSections: loaded.sections,
            reconfiguring: changed,
            animatingDifferences: animatingDifferences,
        )
    }
}
