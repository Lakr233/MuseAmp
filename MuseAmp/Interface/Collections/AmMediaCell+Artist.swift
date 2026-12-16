//
//  AmMediaCell+Artist.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

/// An artist as a list row shows it (UI 3). A value, so Search can show the
/// same row without knowing the Artists screen.
nonisolated struct ArtistRowContent: Hashable {
    let reference: ArtistReference
    let title: String
    /// 0 leaves the part out.
    let albumCount: Int
    /// 0 leaves the part out.
    let songCount: Int
    /// A local file or a cover ID, never a URL.
    let artwork: ArtworkReference?

    init(reference: ArtistReference, title: String, albumCount: Int, songCount: Int, artwork: ArtworkReference?) {
        self.reference = reference
        self.title = title
        self.albumCount = albumCount
        self.songCount = songCount
        self.artwork = artwork
    }

    init(artist: LibraryArtist) {
        self.init(
            reference: ArtistReference(key: artist.key, name: artist.name, serverID: nil),
            title: artist.name.nilIfEmpty ?? String(localized: "Unknown Artist"),
            albumCount: artist.albumCount,
            songCount: artist.songCount,
            artwork: artist.artworkTrackID.map { .localTrack(trackID: $0) },
        )
    }

    /// "3 albums, 27 songs", or "Artist" when neither count is known.
    var subtitle: String {
        let counts = LibrarySummaryText.artistCounts(albums: albumCount, songs: songCount)
        return counts.isEmpty ? String(localized: "Artist") : counts
    }
}

extension AmMediaCell {
    static let artistArtworkSide: CGFloat = 44

    func configure(artist: ArtistRowContent, showsDisclosureIndicator: Bool, paths: LibraryPaths, apiClient: APIClient) {
        configure(
            content: MediaRowContent(
                title: artist.title,
                subtitle: artist.subtitle,
                placeholderIcon: ArtistMenuProvider.symbol,
                cornerRadius: Self.artistArtworkSide / 2,
            ),
            showsDisclosureIndicator: showsDisclosureIndicator,
        )
        loadArtwork(url: artist.artwork?.displayURL(paths: paths, apiClient: apiClient, size: 132))
    }
}
