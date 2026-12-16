//
//  SongLibraryViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

extension SongLibraryViewController {
    func handleDidSelectItem(_ item: LibraryListItem) {
        switch item {
        case let .primary(id):
            guard let album = albumsByID[id] else { return }
            openAlbum(album)
        }
    }

    func buildTrailingSwipeActions(for item: LibraryListItem) -> UISwipeActionsConfiguration? {
        guard !isEditing,
              case let .primary(id) = item,
              let album = albumsByID[id]
        else { return nil }

        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, completion in
            self?.confirmDeleteAlbums([album])
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    func buildContextMenuConfiguration(for item: LibraryListItem, at indexPath: IndexPath) -> UIContextMenuConfiguration? {
        guard let album = albumsByID[item.identifier] else { return nil }
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.buildMenu(for: album) ?? UIMenu()
        }
    }

    func buildMenu(for album: AlbumGroup) -> UIMenu {
        albumMenuProvider.menu(
            for: album,
            onOpen: { [weak self] album in self?.openAlbum(album) },
            onDelete: { [weak self] album in
                guard let self, let album = albumsByID[album.id] else { return }
                confirmDeleteAlbums([album])
            },
        )
    }

    func openAlbum(_ album: AlbumGroup) {
        menus.navigator.open(.album(AlbumReference(album: album)))
    }

    func playbackTracksForVisibleList() -> [PlaybackTrack] {
        albums.flatMap(playbackTracks(for:))
    }

    func playbackTracks(for album: AlbumGroup) -> [PlaybackTrack] {
        localTracks(inAlbumID: album.albumID, context: "playbackTracks")
            .map { $0.playbackTrack(paths: environment.paths) }
    }

    func albumSubtitle(for album: AlbumGroup) -> String {
        [
            album.artistName,
            LibrarySummaryText.songsAndDuration(count: album.trackCount, seconds: album.totalDurationSeconds),
        ].joinedForDisplay
    }
}
