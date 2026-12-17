//
//  AlbumDetailViewController+Menu.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

// MARK: - The page's "…"

extension AlbumDetailViewController {
    /// The album's menu (plan §4.5), from the host: a library album when
    /// one of its songs is on this device, so Export and Delete show.
    var albumMenuSubject: MenuSubject {
        .album(AlbumRef(
            id: album.id.nilIfEmpty ?? reference.albumID ?? "",
            title: album.attributes.name,
            artistName: album.attributes.artistName,
            origin: model.downloadedSongIDs.isEmpty ? .catalog : .library,
        ))
    }

    /// The songs the page shows, so the menu needs no read of its own;
    /// nil while they load, and the menu reads them itself.
    var knownAlbumSongs: @MainActor () -> [SongRef]? {
        { [weak self] in
            guard let self, !tracks.isEmpty else { return nil }
            return tracks.map(songRef(for:))
        }
    }

    /// Always enabled, created once: what applies shows while the songs
    /// load (plan §8.2).
    func makePageButton() -> UIBarButtonItem {
        menus.pageButton(
            .album(AlbumRef(album)),
            subject: { [weak self] in self?.albumMenuSubject },
            knownSongs: knownAlbumSongs,
        )
    }

    /// Play and Shuffle in the header do what the menu's do.
    func playFromHeader(shuffle: Bool) {
        menus.performFirstOffered([shuffle ? .shuffle : .play], on: albumMenuSubject, knownSongs: knownAlbumSongs)
    }
}
