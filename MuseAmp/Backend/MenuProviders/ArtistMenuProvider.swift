//
//  ArtistMenuProvider.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

/// "Go to Artist" for the album page "…" until it moves to the menu host
/// (phase 4): a plain action for one artist, a submenu with one entry per
/// artist for several (main performers first, then guests), nothing when
/// the credit names no performer. Menus from the host plan their own.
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
}
