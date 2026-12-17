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

    var store: PlaylistStore {
        environment.playlistStore
    }

    var sortOption: SortOption = AppPreferences.storedSortOption(
        forKey: AppPreferences.playlistsSortOptionKey,
        defaultValue: .recentlyModified,
    )
    var sortedPlaylists: [Playlist] = []
    var playlistsByID: [UUID: Playlist] = [:]
    private nonisolated(unsafe) var playlistsDidChangeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var playlistArtworkObserver: NSObjectProtocol?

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
                estimatedRowHeight: 72,
                menuPlace: MenuPlace(.playlists),
                menuAccessibilityLabel: String(localized: "Playlist Actions"),
            ),
        )
        // On iPad, Share Playlist points at the row.
        menus.shareAnchor = { [weak self] subject in
            guard let self, let id = subject.playlistID,
                  let indexPath = dataSource.indexPath(for: .primary(id.uuidString))
            else { return nil }
            return tableView.cellForRow(at: indexPath)
        }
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

    override func dequeueCell(for tableView: UITableView, at indexPath: IndexPath, item: LibraryListItem) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: PlaylistCell.reuseID, for: indexPath) as! PlaylistCell
        guard let id = UUID(uuidString: item.identifier), let playlist = playlistsByID[id] else {
            menus.applyAccessibilityActions(to: cell, for: nil)
            return cell
        }
        // The row's menu for VoiceOver and Switch Control (review-p3 M3).
        menus.applyAccessibilityActions(to: cell, for: .playlist(id))
        cell.configure(
            with: playlist,
            subtitle: playlistSubtitle(for: playlist),
            apiClient: environment.apiClient,
            artworkCache: environment.playlistCoverArtworkCache,
            paths: environment.paths,
        )
        cell.accessibilityIdentifier = "playlist.item.\(indexPath.row)"
        return cell
    }

    override func reloadContent(animatingDifferences: Bool?) {
        reloadPlaylists(animated: animatingDifferences ?? true)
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

    override func trailingSwipeActions(for item: LibraryListItem) -> UISwipeActionsConfiguration? {
        buildTrailingSwipeActions(for: item)
    }

    override func contextMenuConfiguration(for item: LibraryListItem, at indexPath: IndexPath) -> UIContextMenuConfiguration? {
        buildContextMenuConfiguration(for: item, at: indexPath)
    }

    override func dragSubject(for item: LibraryListItem) -> MenuSubject? {
        UUID(uuidString: item.identifier).flatMap { playlistsByID[$0] != nil ? .playlist($0) : nil }
    }

    /// A playlist row takes songs; the list around them imports files.
    override func dropTarget(for item: LibraryListItem?) -> MenuDropTarget {
        guard let id = item.flatMap({ UUID(uuidString: $0.identifier) }), playlistsByID[id] != nil else {
            return .library
        }
        return .playlist(id)
    }

    /// Hovering a drag over a playlist opens it, to drop between its songs.
    override func springLoadsRow(_ item: LibraryListItem) -> Bool {
        UUID(uuidString: item.identifier).map { playlistsByID[$0] != nil } ?? false
    }

    override func willPerformPreviewAction(
        for configuration: UIContextMenuConfiguration,
        animator: any UIContextMenuInteractionCommitAnimating,
    ) {
        animator.addCompletion { [weak self] in
            guard let self else { return }
            // A playlist deleted while its preview showed is not opened.
            if let detailViewController = animator.previewViewController as? PlaylistDetailViewController {
                guard store.playlist(for: detailViewController.playlistID) != nil else { return }
                navigationController?.pushViewController(detailViewController, animated: true)
                return
            }
            // By the playlist, never the index path: the row may have moved
            // while the menu was open (B12).
            guard let playlistID = Self.playlistID(of: configuration),
                  store.playlist(for: playlistID) != nil
            else { return }
            openPlaylistDetail(for: playlistID)
        }
    }

    func reloadPlaylists(animated: Bool = true) {
        store.reload()
        playlistsByID = Dictionary(uniqueKeysWithValues: store.playlists.map { ($0.id, $0) })
        applySort()
        applyPlaylistsSnapshot(animated: animated)
        updateNavigationItems()
    }

    func applySort() {
        sortedPlaylists = LibrarySortOrder.sortedPlaylists(store.playlists, by: sortOption)
    }

    func applyPlaylistsSnapshot(animated: Bool) {
        applyListSnapshot(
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
        let entries = allTracks.shuffled().prefix(min(count, allTracks.count)).map(\.playlistEntry)
        store.importPlaylist(name: "Random \(dateFormatter.string(from: Date()))", entries: entries)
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
