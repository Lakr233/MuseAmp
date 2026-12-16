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

/// Loads the Songs and Albums lists in the order of a preference, from the
/// kit's browse queries. Call through `DatabaseManager.read`.
nonisolated extension LibrarySortOrder {
    static func loadSongs(
        from manager: DatabaseManager,
        by option: LibrarySongSortOption,
        trackLastPlayedDates: [String: Date],
    ) throws -> [LibrarySongRow] {
        guard let order = option.browseOrder else {
            // Never played songs keep the title order after the played ones.
            let byTitle = try manager.songs(order: .title).rows
            return PlayHistoryStore.sortedByRecentlyPlayed(byTitle) { trackLastPlayedDates[$0.trackID] }
        }
        return try manager.songs(order: order).rows
    }

    static func loadAlbums(
        from manager: DatabaseManager,
        by option: LibraryAlbumSortOption,
        albumLastPlayedDates: [String: Date],
    ) throws -> [AlbumGroup] {
        guard let order = option.browseOrder else {
            let byTitle = try manager.albums(order: .title).rows
            return PlayHistoryStore.sortedByRecentlyPlayed(byTitle) { albumLastPlayedDates[$0.albumID] }
        }
        return try manager.albums(order: order).rows
    }
}
