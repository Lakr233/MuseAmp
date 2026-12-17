//
//  PlaylistViewController+Editing.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

extension PlaylistViewController {
    func buildEditingMenu() -> UIMenu {
        let selected = selectedPlaylists()
        let selectedIDs = Set(selected.map(\.id))
        let candidates = store.playlists.filter { !selectedIDs.contains($0.id) }

        return SelectionEditingMenuBuilder.build(
            hasSelection: !selected.isEmpty,
            emptyMenu: { UIMenu(children: [buildSortMenu()]) },
            availablePlaylists: candidates,
            playlistMenuProvider: menus.playlist,
            selectedEntries: { [weak self] in self?.selectedPlaylistSongs() ?? [] },
            onCreatePlaylist: { [weak self] in self?.createPlaylistFromSelection() },
            onDelete: { [weak self] in self?.deleteSelectedTapped() },
        )
    }

    func selectedPlaylistSongs() -> [PlaylistEntry] {
        selectedPlaylists().flatMap(\.songs)
    }

    func createPlaylistFromSelection() {
        let entries = selectedPlaylistSongs()
        guard !entries.isEmpty else { return }
        CreatePlaylistAlertPresenter.present(on: self, store: store, entries: entries) { [weak self] _ in
            self?.reloadPlaylists()
        }
    }

    func buildPlaylistMenu() -> UIMenu {
        let importAction = UIAction(
            title: String(localized: "Import Playlist"),
            image: UIImage(systemName: "square.and.arrow.down"),
        ) { [weak self] _ in
            self?.playlistTransferCoordinator.presentImportPicker()
        }
        let manageSection = UIMenu(options: .displayInline, children: [makeSelectAction(), importAction])
        return UIMenu(children: [buildSortMenu(), manageSection])
    }

    func buildSortMenu() -> UIMenu {
        LibraryUI.makeSortMenu(selected: sortOption) { [weak self] option in
            self?.sortPlaylists(by: option)
        }
    }

    func deleteSelectedTapped() {
        let playlists = selectedPlaylists()
        guard !playlists.isEmpty else { return }

        let isSingle = playlists.count == 1
        let title = isSingle ? String(localized: "Delete Playlist") : String(localized: "Delete Playlists")
        let message = if isSingle {
            String(localized: "Delete \"\(playlists[0].name)\"? This cannot be undone.")
        } else {
            String(localized: "Delete \(playlists.count) selected playlists? This cannot be undone.")
        }

        ConfirmationAlertPresenter.present(
            on: self,
            title: title,
            message: message,
            confirmTitle: isSingle ? String(localized: "Delete") : String(localized: "Delete Playlists"),
            confirmStyle: .destructive,
        ) { [weak self] in
            self?.store.deletePlaylists(ids: playlists.map(\.id))
            self?.setEditing(false, animated: true)
            self?.reloadPlaylists()
        }
    }

    func selectedPlaylists() -> [Playlist] {
        selectedPrimaryIdentifiers()
            .compactMap(UUID.init(uuidString:))
            .compactMap { playlistsByID[$0] }
    }

    func sortPlaylists(by option: SortOption) {
        sortOption = option
        AppPreferences.setStoredSortOption(option, forKey: AppPreferences.playlistsSortOptionKey)
        applySort()
        applyPlaylistsSnapshot(animated: true)
        updateNavigationItems()
    }
}
