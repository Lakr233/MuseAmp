//
//  LibrarySortOrder.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

import Foundation
import MuseAmpDatabaseKit

/// How the Albums list is ordered. The raw values are stored in preferences.
nonisolated enum LibraryAlbumSortOption: String, CaseIterable {
    case album
    case artist
    /// Stored as "recentlyModified", the option it replaced, so the saved
    /// choice carries over.
    case recentlyAdded = "recentlyModified"
    case recentlyPlayed
    case trackCount
    case duration
}

/// How the Songs list is ordered. The raw values are stored in preferences.
nonisolated enum LibrarySongSortOption: String, CaseIterable {
    case title
    case artist
    case album
    /// Stored as "recentlyModified", the option it replaced, so the saved
    /// choice carries over.
    case recentlyAdded = "recentlyModified"
    case recentlyPlayed
    case duration
}

/// How the Artists list is ordered. The raw values are stored in preferences.
nonisolated enum LibraryArtistSortOption: String, CaseIterable {
    case name
    case recentlyAdded
    case songCount
}

/// How the playlist list is ordered. The raw values are stored in preferences.
nonisolated enum LibraryPlaylistSortOption: String, CaseIterable {
    case name
    case trackCount
    case duration
    case recentlyModified
    case recentlyCreated
}

/// The library orderings shared by every interface that lists albums, songs
/// or playlists, so they all show the same order for the same preference.
nonisolated enum LibrarySortOrder {
    static var storedAlbumSortOption: LibraryAlbumSortOption {
        AppPreferences.storedSortOption(
            forKey: AppPreferences.libraryAlbumSortOptionKey,
            defaultValue: .album,
        )
    }

    static var storedSongSortOption: LibrarySongSortOption {
        AppPreferences.storedSortOption(
            forKey: AppPreferences.songsSortOptionKey,
            defaultValue: .title,
        )
    }

    static var storedArtistSortOption: LibraryArtistSortOption {
        AppPreferences.storedSortOption(
            forKey: AppPreferences.artistsSortOptionKey,
            defaultValue: .name,
        )
    }

    static var storedPlaylistSortOption: LibraryPlaylistSortOption {
        AppPreferences.storedSortOption(
            forKey: AppPreferences.playlistsSortOptionKey,
            defaultValue: .recentlyModified,
        )
    }

    // MARK: - Albums

    static func sortedAlbums(
        _ albums: [AlbumGroup],
        by option: LibraryAlbumSortOption,
        albumLastPlayedDates: [String: Date],
    ) -> [AlbumGroup] {
        switch option {
        case .album:
            sortByText(albums, keys: [\.albumTitle, \.artistName])
        case .artist:
            sortByText(albums, keys: [\.artistName, \.albumTitle])
        case .recentlyAdded:
            sortByDescending(albums, value: { $0.latestAddedAt ?? $0.latestModifiedAt ?? .distantPast }, tieBreaker: \.albumTitle)
        case .recentlyPlayed:
            // An album's recency is the latest play of any of its songs; albums
            // never played keep the default (album title) order after the played ones.
            PlayHistoryStore.sortedByRecentlyPlayed(sortByText(albums, keys: [\.albumTitle, \.artistName])) {
                albumLastPlayedDates[$0.albumID]
            }
        case .trackCount:
            sortByDescending(albums, value: \.trackCount, tieBreaker: \.albumTitle)
        case .duration:
            sortByDescending(albums, value: \.totalDurationSeconds, tieBreaker: \.albumTitle)
        }
    }

    // MARK: - Songs

    static func sortedTracks(
        _ tracks: [AudioTrackRecord],
        by option: LibrarySongSortOption,
        trackLastPlayedDates: [String: Date],
    ) -> [AudioTrackRecord] {
        switch option {
        case .title:
            sortByText(tracks, keys: [\.title, \.artistName])
        case .artist:
            sortByText(tracks, keys: [\.artistName, \.albumTitle, \.title])
        case .album:
            tracks.sorted {
                let albumOrder = $0.albumTitle.localizedCaseInsensitiveCompare($1.albumTitle)
                if albumOrder != .orderedSame {
                    return albumOrder == .orderedAscending
                }
                // Albums that share a title stay apart.
                if $0.albumID != $1.albumID {
                    return $0.albumID < $1.albumID
                }
                return AudioTrackRecord.isInAlbumOrder($0, $1)
            }
        case .recentlyAdded:
            tracks.sorted { $0.createdAt > $1.createdAt }
        case .recentlyPlayed:
            // Songs never played keep the default (title) order after the played ones.
            PlayHistoryStore.sortedByRecentlyPlayed(sortByText(tracks, keys: [\.title, \.artistName])) {
                trackLastPlayedDates[$0.trackID]
            }
        case .duration:
            sortByDescending(tracks, value: \.durationSeconds, tieBreaker: \.title)
        }
    }

    // MARK: - Playlists

    static func sortedPlaylists(
        _ playlists: [Playlist],
        by option: LibraryPlaylistSortOption,
    ) -> [Playlist] {
        switch option {
        case .name:
            sortByText(playlists, keys: [\.name])
        case .trackCount:
            sortByDescending(playlists, value: { $0.songs.count }, tieBreaker: \.name)
        case .duration:
            sortByDescending(
                playlists,
                value: { $0.songs.reduce(0) { $0 + ($1.durationMillis ?? 0) } },
                tieBreaker: \.name,
            )
        case .recentlyModified:
            sortByDescending(playlists, value: \.updatedAt, tieBreaker: \.name)
        case .recentlyCreated:
            sortByDescending(playlists, value: \.createdAt, tieBreaker: \.name)
        }
    }

    private static func sortByText<T>(_ items: [T], keys: [(T) -> String]) -> [T] {
        items.sorted { lhs, rhs in
            for key in keys {
                let order = key(lhs).localizedCaseInsensitiveCompare(key(rhs))
                if order != .orderedSame {
                    return order == .orderedAscending
                }
            }
            return false
        }
    }

    private static func sortByDescending<T>(
        _ items: [T],
        value: (T) -> some Comparable,
        tieBreaker: (T) -> String,
    ) -> [T] {
        items.sorted { lhs, rhs in
            let leftValue = value(lhs)
            let rightValue = value(rhs)
            if leftValue != rightValue {
                return leftValue > rightValue
            }
            return tieBreaker(lhs).localizedCaseInsensitiveCompare(tieBreaker(rhs)) == .orderedAscending
        }
    }
}
