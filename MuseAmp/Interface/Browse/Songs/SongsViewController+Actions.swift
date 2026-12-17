//
//  SongsViewController+Actions.swift
//  MuseAmp
//

import MuseAmpDatabaseKit
import UIKit

extension SongsViewController {
    func selectedTracks() -> [LibrarySongRow] {
        (tableView.indexPathsForSelectedRows ?? []).compactMap {
            dataSource.itemIdentifier(for: $0).flatMap(song(for:))
        }
    }

    func selectedPlaylistEntries() -> [PlaylistEntry] {
        selectedTracks().map { $0.playbackTrack(paths: environment.paths).playlistEntry }
    }

    func deleteSelectedTapped() {
        let tracks = selectedTracks()
        guard !tracks.isEmpty else { return }

        let message = tracks.count == 1
            ? String(localized: "Delete \"\(tracks[0].title)\"? This cannot be undone.")
            : String(localized: "Delete \(tracks.count) songs? This cannot be undone.")

        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Delete Songs"),
            message: message,
            confirmTitle: String(localized: "Delete"),
            confirmStyle: .destructive,
        ) { [weak self] in
            guard let self else { return }
            environment.libraryDatabase.removeTracks(trackIDs: tracks.map(\.trackID))
            environment.playbackController.removeTracksFromQueue(trackIDs: Set(tracks.map(\.trackID)))
            reloadTracks()
            setEditing(false, animated: true)
        }
    }

    func exportSelectedSongs() {
        let items = selectedTracks().map { $0.exportItem(paths: environment.paths) }
        guard !items.isEmpty else { return }
        menus.export.present(items: items, barButtonItem: navigationItem.rightBarButtonItem)
    }

    func createPlaylistFromSelection() {
        let entries = selectedPlaylistEntries()
        guard !entries.isEmpty else { return }
        CreatePlaylistAlertPresenter.present(
            on: self,
            store: environment.playlistStore,
            entries: entries,
        )
    }

    func buildEditingMenu() -> UIMenu {
        SelectionEditingMenuBuilder.build(
            hasSelection: !selectedTracks().isEmpty,
            emptyMenu: { UIMenu(children: [buildSortMenu()]) },
            availablePlaylists: environment.playlistStore.playlists,
            playlistMenuProvider: menus.playlist,
            selectedEntries: { [weak self] in self?.selectedPlaylistEntries() ?? [] },
            onCreatePlaylist: { [weak self] in self?.createPlaylistFromSelection() },
            onExport: { [weak self] in self?.exportSelectedSongs() },
            copyActions: [
                UIAction(title: String(localized: "Song Names"), image: UIImage(systemName: "music.note.list")) { [weak self] _ in
                    UIPasteboard.general.string = self?.selectedTracks().map(\.title).joined(separator: "\n")
                },
                UIAction(title: String(localized: "Artist Names"), image: UIImage(systemName: "person.text.rectangle")) { [weak self] _ in
                    UIPasteboard.general.string = self?.selectedTracks().map(\.artistName).joined(separator: "\n")
                },
            ],
            onDelete: { [weak self] in self?.deleteSelectedTapped() },
        )
    }
}
