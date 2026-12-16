//
//  ArtistMenuProvider.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

/// "Go to Artist" for songs and albums (UI 9): a plain action for one
/// artist, a submenu with one entry per artist for several (main performers
/// first, then guests), nothing when the credit names no performer.
@MainActor
enum ArtistMenuProvider {
    static let symbol = "music.mic"

    /// `excluding` is the artist whose page the menu opens on: going there
    /// again would do nothing.
    static func goToArtist(
        _ artists: [ArtistReference],
        excluding excludedKey: String? = nil,
        open: @escaping (ArtistReference) -> Void,
    ) -> UIMenuElement? {
        let artists = artists.filter { artist in
            artist.key != excludedKey && ArtistIdentity.kind(forKey: artist.key) == .artist
        }
        guard let first = artists.first else {
            return nil
        }
        let title = String(localized: "Go to Artist")
        let image = UIImage(systemName: symbol)
        guard artists.count > 1 else {
            return UIAction(title: title, image: image) { _ in open(first) }
        }
        return UIMenu(title: title, image: image, children: artists.map { artist in
            UIAction(title: artist.name, image: image) { _ in open(artist) }
        })
    }

    /// The same, with the artists read when the menu opens, so a menu never
    /// shows a credit list from before the library changed.
    static func deferredGoToArtist(
        excluding excludedKey: String? = nil,
        load: @escaping @MainActor () async -> [ArtistReference],
        open: @escaping (ArtistReference) -> Void,
    ) -> UIMenuElement {
        UIDeferredMenuElement.uncached { completion in
            Task { @MainActor in
                let artists = await load()
                completion(goToArtist(artists, excluding: excludedKey, open: open).map { [$0] } ?? [])
            }
        }
    }

    /// Go to Artist for a song, from its credits.
    static func goToArtist(
        forTrackID trackID: String?,
        artistName: String,
        excluding excludedKey: String? = nil,
        environment: AppEnvironment,
        open: @escaping (ArtistReference) -> Void,
    ) -> UIMenuElement {
        let resolver = environment.libraryResolver
        return deferredGoToArtist(excluding: excludedKey, load: {
            await resolver.artistReferences(forTrackID: trackID, fallbackArtistName: artistName)
        }, open: open)
    }

    /// Go to Artist for an album, from its owners.
    static func goToArtist(
        forAlbumID albumID: String?,
        artistName: String,
        excluding excludedKey: String? = nil,
        environment: AppEnvironment,
        open: @escaping (ArtistReference) -> Void,
    ) -> UIMenuElement {
        let resolver = environment.libraryResolver
        return deferredGoToArtist(excluding: excludedKey, load: {
            await resolver.artistReferences(forAlbumID: albumID, fallbackArtistName: artistName)
        }, open: open)
    }
}
