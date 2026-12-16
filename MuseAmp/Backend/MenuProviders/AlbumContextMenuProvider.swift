//
//  AlbumContextMenuProvider.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

/// The menu of an album in the library, the same in the album list and in
/// Search.
final class AlbumContextMenuProvider {
    private let environment: AppEnvironment
    private let menus: MediaMenuDependencies

    init(environment: AppEnvironment, menus: MediaMenuDependencies) {
        self.environment = environment
        self.menus = menus
    }

    func menu(
        for album: AlbumGroup,
        onOpen: @escaping (AlbumGroup) -> Void,
        onDelete: @escaping (AlbumGroup) -> Void,
    ) -> UIMenu {
        let openAction = UIAction(
            title: String(localized: "Open Album"),
            image: UIImage(systemName: "chevron.right"),
        ) { _ in
            onOpen(album)
        }

        let goToArtist = ArtistMenuProvider.goToArtist(
            forAlbumID: album.albumID,
            artistName: album.artistName,
            environment: environment,
        ) { [weak self] artist in
            self?.menus.navigator.open(.artist(artist))
        }

        let exportAction = UIAction(
            title: String(localized: "Export"),
            image: UIImage(systemName: "square.and.arrow.up"),
        ) { [weak self] _ in
            guard let self else { return }
            let items = tracks(in: album).map { $0.exportItem(paths: self.environment.paths) }
            guard !items.isEmpty else { return }
            menus.export.present(items: items)
        }

        let copyMenu = CopyMenuProvider.albumMenu(
            albumName: album.albumTitle,
            artistName: album.artistName,
            songNames: tracks(in: album).map(\.title),
        )

        let deleteAction = UIAction(
            title: String(localized: "Delete Album"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive,
        ) { _ in
            onDelete(album)
        }

        let playbackActions = menus.playback.listPrimaryActions(
            tracksProvider: { [weak self] in
                guard let self else { return [] }
                return tracks(in: album).map { $0.playbackTrack(paths: self.environment.paths) }
            },
            sourceProvider: { .album(id: album.id) },
        )

        let sections = [playbackActions, [openAction, goToArtist, exportAction], [copyMenu], [deleteAction]]
        return UIMenu(children: sections.compactMap(MenuSectionProvider.inline))
    }

    func tracks(in album: AlbumGroup) -> [AudioTrackRecord] {
        LibraryUI.localTracks(
            inAlbumID: album.albumID,
            databaseManager: environment.databaseManager,
            caller: self,
            context: "albumContextMenu",
        )
    }
}
