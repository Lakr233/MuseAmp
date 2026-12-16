//
//  LibraryRoute+Pages.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SubsonicClientKit
import UIKit

/// The two halves of every `LibraryRoute` case: reading the value off a
/// page, and building the page from the value.
@MainActor
enum LibraryRoutePages {
    /// The value that rebuilds `page`, or nil for a page without one, such
    /// as a settings subpage. A stack is carried up to its first such page.
    static func route(of page: UIViewController) -> LibraryRoute? {
        switch page {
        case let albumPage as AlbumDetailViewController:
            albumRoute(of: albumPage).map(LibraryRoute.album)
        case let playlistPage as PlaylistDetailViewController:
            .playlist(playlistPage.playlistID)
        case is DownloadsViewController:
            .downloads
        default:
            nil
        }
    }

    static func makePage(for route: LibraryRoute, environment: AppEnvironment) -> UIViewController {
        switch route {
        case let .album(album):
            if let songID = album.songID {
                AlbumDetailViewController(
                    songID: songID,
                    albumID: nil,
                    albumName: album.shown.attributes.name,
                    artistName: album.shown.attributes.artistName,
                    environment: environment,
                )
            } else {
                AlbumDetailViewController(
                    album: album.shown,
                    environment: environment,
                    highlightSongs: album.highlightSongIDs,
                )
            }
        case let .playlist(playlistID):
            PlaylistDetailViewController(playlistID: playlistID, environment: environment)
        case .downloads:
            DownloadsViewController(environment: environment)
        }
    }

    private static func albumRoute(of page: AlbumDetailViewController) -> AlbumRoute? {
        let albumID = page.album.id
        if albumID.isKnownAlbumID {
            return AlbumRoute(
                albumID: albumID,
                songID: nil,
                highlightSongIDs: page.highlightSongIDs.sorted(),
                shown: page.album,
            )
        }
        // Opened from a song whose album has not resolved yet.
        guard let songID = page.pendingSongID else { return nil }
        return AlbumRoute(
            albumID: "",
            songID: songID,
            highlightSongIDs: [songID],
            shown: page.album,
        )
    }
}
