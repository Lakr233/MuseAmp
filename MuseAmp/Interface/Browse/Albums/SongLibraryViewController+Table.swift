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
            self?.deleteAlbum(album)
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
            onDelete: { [weak self] album in self?.deleteAlbum(album) },
        )
    }

    func openAlbum(_ album: AlbumGroup) {
        menus.albumNavigation.pushAlbumDetail(
            albumID: album.albumID,
            albumName: album.albumTitle,
            artistName: album.artistName,
        )
    }

    func playbackTracksForVisibleList() -> [PlaybackTrack] {
        albums.flatMap(playbackTracks(for:))
    }

    func playbackTracks(for album: AlbumGroup) -> [PlaybackTrack] {
        localTracks(inAlbumID: album.albumID, context: "playbackTracks")
            .map { $0.playbackTrack(paths: environment.paths) }
    }

    func albumSubtitle(for album: AlbumGroup) -> String {
        let songSummary = album.trackCount == 1
            ? String(localized: "1 song")
            : String(localized: "\(album.trackCount) songs")
        let durationMinutes = Int((album.totalDurationSeconds / 60).rounded())

        var subtitleParts = [album.artistName, songSummary]
        if durationMinutes > 0 {
            subtitleParts.append(String(localized: "\(durationMinutes) min"))
        }
        return subtitleParts.joinedForDisplay
    }
}
