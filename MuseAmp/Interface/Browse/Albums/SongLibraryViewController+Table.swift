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

    /// Delete from Library, which asks first: the row slides back while
    /// the alert shows.
    func buildTrailingSwipeActions(for item: LibraryListItem) -> UISwipeActionsConfiguration? {
        guard !isEditing,
              case let .primary(id) = item,
              let album = albumsByID[id]
        else { return nil }
        return menus.trailingSwipe(.album(AlbumRef(album)))
    }

    func buildContextMenuConfiguration(for item: LibraryListItem, at _: IndexPath) -> UIContextMenuConfiguration? {
        guard let album = albumsByID[item.identifier] else { return nil }
        return menus.contextMenu(.album(AlbumRef(album)), rowKey: item.identifier)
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
