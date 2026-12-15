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

        case let .searchResult(trackID):
            guard let track = tracksByID[trackID] else { return }
            openAlbumForTrack(track)
        }
    }

    func buildTrailingSwipeActions(for item: LibraryListItem) -> UISwipeActionsConfiguration? {
        guard !isEditing, !isSearchActive,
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
        let album: AlbumGroup? = switch item {
        case let .primary(id):
            albumsByID[id]
        case let .searchResult(trackID):
            tracksByID[trackID].flatMap { albumsByID[$0.albumID] }
        }
        guard let album else { return nil }
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.buildMenu(for: album) ?? UIMenu()
        }
    }

    func buildMenu(for album: AlbumGroup) -> UIMenu {
        let openAlbumAction = UIAction(
            title: String(localized: "Open Album"),
            image: UIImage(systemName: "chevron.right"),
        ) { [weak self] _ in
            self?.openAlbum(album)
        }

        let exportAction = UIAction(
            title: String(localized: "Export"),
            image: UIImage(systemName: "square.and.arrow.up"),
        ) { [weak self] _ in
            guard let self else { return }
            let items = exportItems(for: album)
            guard !items.isEmpty else { return }
            menus.export.present(items: items)
        }

        let songNames = localTracks(inAlbumID: album.albumID, context: "buildMenu").map(\.title)
        let copyMenu = CopyMenuProvider.albumMenu(
            albumName: album.albumTitle,
            artistName: album.artistName,
            songNames: songNames,
        )

        let deleteAction = UIAction(
            title: String(localized: "Delete Album"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive,
        ) { [weak self] _ in
            guard let self, let album = albumsByID[album.id] else { return }
            deleteAlbum(album)
        }

        var sections: [UIMenuElement] = []
        if let playbackSection = MenuSectionProvider.inline(
            menus.playback.listPrimaryActions(
                tracksProvider: { [weak self] in self?.playbackTracks(for: album) ?? [] },
                sourceProvider: { .album(id: album.id) },
            ),
        ) {
            sections.append(playbackSection)
        }
        if let openSection = MenuSectionProvider.inline([openAlbumAction, exportAction]) {
            sections.append(openSection)
        }
        sections.append(UIMenu(options: .displayInline, children: [copyMenu]))
        sections.append(UIMenu(options: .displayInline, children: [deleteAction]))
        return UIMenu(children: sections)
    }

    func openAlbum(_ album: AlbumGroup) {
        menus.albumNavigation.pushAlbumDetail(
            albumID: album.albumID,
            albumName: album.albumTitle,
            artistName: album.artistName,
        )
    }

    func openAlbumForTrack(_ track: AudioTrackRecord) {
        guard let album = albumsByID[track.albumID] else {
            AppLog.warning(self, "openAlbumForTrack: no album found for trackID=\(track.trackID)")
            return
        }
        menus.albumNavigation.pushAlbumDetail(
            albumID: album.albumID,
            albumName: album.albumTitle,
            artistName: album.artistName,
            highlightSongs: [track.trackID],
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
