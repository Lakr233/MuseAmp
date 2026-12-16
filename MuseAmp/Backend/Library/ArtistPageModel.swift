//
//  ArtistPageModel.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation
import MuseAmpDatabaseKit

/// The artist page without its views (UI 4 and 8), on the album page's
/// rules (`CatalogPageModel`).
typealias ArtistPageModel = CatalogPageModel<ResolvedArtist>

extension CatalogPageModel where Page == ResolvedArtist {
    convenience init(
        reference: ArtistReference,
        resolver: ArtistUpdatesProviding,
        availability: AnyPublisher<CatalogAvailability, Never>,
        initialAvailability: CatalogAvailability,
        serverAnswers: AnyPublisher<Void, Never>,
        scheduler: AlbumPageScheduling = TaskAlbumPageScheduler(),
    ) {
        self.init(
            reference: reference,
            updates: { resolver.artistUpdates(for: $0, refresh: $1) },
            stored: { await resolver.storedArtist(for: $0) },
            availability: availability,
            initialAvailability: initialAvailability,
            serverAnswers: serverAnswers,
            scheduler: scheduler,
        )
    }

    convenience init(reference: ArtistReference, resolver: ArtistUpdatesProviding, monitor: ServerAvailabilityMonitor) {
        self.init(
            reference: reference,
            updates: { resolver.artistUpdates(for: $0, refresh: $1) },
            stored: { await resolver.storedArtist(for: $0) },
            monitor: monitor,
        )
    }
}

extension CatalogPageTypes.State where Page == ResolvedArtist {
    var artist: ResolvedArtist {
        page
    }
}

nonisolated extension ResolvedArtist: CatalogPage {
    static func hints(for reference: ArtistReference, availability: CatalogAvailability) -> ResolvedArtist {
        ArtistMerge.resolve(reference: reference, library: nil, server: [], availability: availability, refresh: nil)
    }

    var hasRows: Bool {
        !ownAlbums.isEmpty || !appearsOn.isEmpty || !songs.isEmpty
    }

    var hasOnlyHints: Bool {
        !isInLibrary && serverArtistIDs.isEmpty
    }

    /// Six album rows, as many as a phone shows.
    var placeholderCount: Int {
        6
    }

    var downloadedSongIDs: Set<String> {
        []
    }

    func isTouched(by change: LibraryChange, opener: ArtistReference) -> Bool {
        if change.touchesTracks || change.artistKeys.contains(opener.key) {
            return true
        }
        let shownAlbumIDs = Set(ownAlbums.map(\.id) + appearsOn.map(\.id))
        return !change.albumIDs.isDisjoint(with: shownAlbumIDs)
    }

    func libraryReference(from opener: ArtistReference) -> ArtistReference {
        opener
    }
}
