//
//  SongLibraryViewController+Actions.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

// MARK: - Actions

extension SongLibraryViewController {
    func refreshLibrary() {
        ProgressActionPresenter.run(
            on: self,
            title: String(localized: "Refreshing Library"),
            message: String(localized: "Scanning saved songs..."),
            action: { [database = environment.libraryDatabase] in _ = try await database.syncLibrary() },
            completion: { [weak self] in self?.reloadAlbums() },
        )
    }

    func deleteSelectedTapped() {
        let albumsToDelete = selectedAlbums()
        guard !albumsToDelete.isEmpty else { return }
        deleteAlbums(albumsToDelete)
        reloadAlbums()
        setEditing(false, animated: true)
    }

    func deleteAlbum(_ album: AlbumGroup) {
        deleteAlbums([album])
        reloadAlbums()
    }

    func deleteAlbums(_ albumsToDelete: [AlbumGroup]) {
        let allTracks = albumsToDelete.flatMap { localTracks(inAlbumID: $0.albumID, context: "deleteAlbums") }
        environment.libraryDatabase.removeTracks(allTracks)
        environment.playbackController.removeTracksFromQueue(trackIDs: Set(allTracks.map(\.trackID)))
    }

    func selectedAlbums() -> [AlbumGroup] {
        selectedPrimaryIdentifiers().compactMap { albumsByID[$0] }
    }

    func sortAlbums(by option: SortOption) {
        sortOption = option
        AppPreferences.setStoredSortOption(option, forKey: AppPreferences.libraryAlbumSortOptionKey)
        applySort()
        albumsByID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
        applyAlbumsSnapshot()
        updateNavigationItems()
    }

    func exportSelectedAlbums() {
        let items = selectedAlbums().flatMap(exportItems(for:))
        guard !items.isEmpty else { return }
        menus.export.present(items: items, barButtonItem: navigationItem.rightBarButtonItem)
    }

    func selectedAlbumTracks() -> [AudioTrackRecord] {
        selectedAlbums().flatMap { localTracks(inAlbumID: $0.albumID, context: "selectedAlbumTracks") }
    }

    func selectedPlaylistEntries() -> [PlaylistEntry] {
        selectedAlbumTracks().map { $0.playbackTrack(paths: environment.paths).playlistEntry }
    }

    func exportItems(for album: AlbumGroup) -> [SongExportItem] {
        localTracks(inAlbumID: album.albumID, context: "exportItems")
            .map { $0.exportItem(paths: environment.paths) }
    }

    func createPlaylistFromSelection() {
        let entries = selectedPlaylistEntries()
        guard !entries.isEmpty else { return }
        CreatePlaylistAlertPresenter.present(
            on: self,
            store: environment.playlistStore,
            initialName: selectedAlbums().first?.albumTitle ?? "",
            entries: entries,
        )
    }
}

// MARK: - Menu Builders

extension SongLibraryViewController {
    func buildEditingMenu() -> UIMenu {
        SelectionEditingMenuBuilder.build(
            hasSelection: !selectedAlbums().isEmpty,
            emptyMenu: { UIMenu(children: [buildSortMenu()]) },
            availablePlaylists: environment.playlistStore.playlists,
            playlistMenuProvider: menus.playlist,
            selectedEntries: { [weak self] in self?.selectedPlaylistEntries() ?? [] },
            onCreatePlaylist: { [weak self] in self?.createPlaylistFromSelection() },
            onExport: { [weak self] in self?.exportSelectedAlbums() },
            copyActions: [
                UIAction(title: String(localized: "Album Names"), image: UIImage(systemName: "rectangle.stack")) { [weak self] _ in
                    UIPasteboard.general.string = self?.selectedAlbums().map(\.albumTitle).joined(separator: "\n")
                },
                UIAction(title: String(localized: "Artist Names"), image: UIImage(systemName: "person.text.rectangle")) { [weak self] _ in
                    UIPasteboard.general.string = self?.selectedAlbums().map(\.artistName).joined(separator: "\n")
                },
                UIAction(title: String(localized: "All Song Names"), image: UIImage(systemName: "music.note.list")) { [weak self] _ in
                    UIPasteboard.general.string = self?.selectedAlbumTracks().map(\.title).joined(separator: "\n")
                },
            ],
            onDelete: { [weak self] in self?.deleteSelectedTapped() },
        )
    }

    func buildSortMenu() -> UIMenu {
        LibraryUI.makeSortMenu(selected: sortOption) { [weak self] option in
            self?.sortAlbums(by: option)
        }
    }

    func buildLibraryMenu() -> UIMenu {
        var sections: [UIMenuElement] = []

        if let playbackSection = MenuSectionProvider.inline(
            menus.playback.listPrimaryActions(
                tracksProvider: { [weak self] in self?.playbackTracksForVisibleList() ?? [] },
                sourceProvider: { .library },
            ),
        ) {
            sections.append(playbackSection)
        }

        sections.append(buildSortMenu())

        let refresh = UIAction(
            title: String(localized: "Refresh"),
            image: UIImage(systemName: "arrow.clockwise"),
        ) { [weak self] _ in
            self?.refreshLibrary()
        }
        if let manageSection = MenuSectionProvider.inline([makeSelectAction(), refresh]) {
            sections.append(manageSection)
        }

        return UIMenu(children: sections)
    }
}
