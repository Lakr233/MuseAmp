//
//  LibrarySortOrder+Browse.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

nonisolated extension LibrarySongSortOption {
    /// The kit order behind this option; nil for orders the app computes
    /// itself (play history lives outside the database).
    var browseOrder: LibrarySongOrder? {
        switch self {
        case .title: .title
        case .artist: .artist
        case .album: .album
        case .recentlyAdded: .recentlyAdded
        case .recentlyPlayed: nil
        case .duration: .duration
        }
    }
}

nonisolated extension LibraryAlbumSortOption {
    var browseOrder: LibraryAlbumOrder? {
        switch self {
        case .album: .title
        case .artist: .artist
        case .recentlyAdded: .recentlyAdded
        case .recentlyPlayed: nil
        case .trackCount: .trackCount
        case .duration: .duration
        }
    }
}

nonisolated extension LibraryArtistSortOption {
    var browseOrder: LibraryArtistOrder {
        switch self {
        case .name: .name
        case .recentlyAdded: .recentlyAdded
        case .songCount: .songCount
        }
    }
}

/// Loads the Songs, Albums and Artists lists in the order of a preference,
/// with the letter sections the order has, from the kit's browse queries.
/// Call through `DatabaseManager.read`.
nonisolated extension LibrarySortOrder {
    static func loadSongs(
        from manager: DatabaseManager,
        by option: LibrarySongSortOption,
        scope: LibrarySongScope = .all,
        trackLastPlayedDates: [String: Date],
    ) throws -> LibraryList<LibrarySongRow> {
        guard let order = option.browseOrder else {
            // Never played songs keep the title order after the played ones.
            return try manager.songs(order: .title, scope: scope).reordered { byTitle in
                PlayHistoryStore.sortedByRecentlyPlayed(byTitle) { trackLastPlayedDates[$0.trackID] }
            }
        }
        return try manager.songs(order: order, scope: scope)
    }

    static func loadAlbums(
        from manager: DatabaseManager,
        by option: LibraryAlbumSortOption,
        albumLastPlayedDates: [String: Date],
    ) throws -> LibraryList<AlbumGroup> {
        guard let order = option.browseOrder else {
            return try manager.albums(order: .title).reordered { byTitle in
                PlayHistoryStore.sortedByRecentlyPlayed(byTitle) { albumLastPlayedDates[$0.albumID] }
            }
        }
        return try manager.albums(order: order)
    }
}

private nonisolated extension LibraryList {
    /// The same read in an order of the app's own, which has no letters.
    func reordered(_ reorder: ([Row]) -> [Row]) -> LibraryList {
        LibraryList(rows: reorder(rows), sections: [], generation: generation, isComplete: isComplete)
    }
}
