//
//  LibraryRoute+Pages.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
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
            albumReference(of: albumPage).map(LibraryRoute.album)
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
        case let .album(reference):
            AlbumDetailViewController(reference: reference, environment: environment)
        case let .playlist(playlistID):
            PlaylistDetailViewController(playlistID: playlistID, environment: environment)
        case .downloads:
            DownloadsViewController(environment: environment)
        }
    }

    /// The page's reference with the album ID the page found and what it
    /// shows now, so the rebuilt page opens on the same header at once.
    private static func albumReference(of page: AlbumDetailViewController) -> AlbumReference? {
        let reference = page.reference.resolving(albumID: page.model.resolvedAlbumID)
        guard reference.isOpenable else { return nil }
        let shown = page.model.state.album
        return AlbumReference(
            albumID: reference.albumID,
            songID: reference.songID,
            title: shown.title.nilIfEmpty ?? reference.title,
            artistName: shown.artistLine.nilIfEmpty ?? reference.artistName,
            artwork: shown.artwork ?? reference.artwork,
            highlightSongIDs: page.highlightSongIDs.sorted(),
        )
    }
}
