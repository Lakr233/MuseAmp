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
    case recentlyModified
    case recentlyPlayed
    case trackCount
    case duration
}

/// How the Songs list is ordered. The raw values are stored in preferences.
nonisolated enum LibrarySongSortOption: String, CaseIterable {
    case title
    case artist
    case album
    case recentlyModified
    case recentlyPlayed
    case duration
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
            sortedAlbumsByTitle(albums)
        case .artist:
            albums.sorted {
                let artistOrder = $0.artistName.localizedCaseInsensitiveCompare($1.artistName)
                if artistOrder != .orderedSame {
                    return artistOrder == .orderedAscending
                }
                return $0.albumTitle.localizedCaseInsensitiveCompare($1.albumTitle) == .orderedAscending
            }
        case .recentlyModified:
            albums.sorted {
                let lhs = $0.latestModifiedAt ?? .distantPast
                let rhs = $1.latestModifiedAt ?? .distantPast
                if lhs != rhs {
                    return lhs > rhs
                }
                return $0.albumTitle.localizedCaseInsensitiveCompare($1.albumTitle) == .orderedAscending
            }
        case .recentlyPlayed:
            // An album's recency is the latest play of any of its songs; albums
            // never played keep the default (album title) order after the played ones.
            PlayHistoryStore.sortedByRecentlyPlayed(sortedAlbumsByTitle(albums)) {
                albumLastPlayedDates[$0.albumID]
            }
        case .trackCount:
            albums.sorted {
                if $0.trackCount != $1.trackCount {
                    return $0.trackCount > $1.trackCount
                }
                return $0.albumTitle.localizedCaseInsensitiveCompare($1.albumTitle) == .orderedAscending
            }
        case .duration:
            albums.sorted {
                if $0.totalDurationSeconds != $1.totalDurationSeconds {
                    return $0.totalDurationSeconds > $1.totalDurationSeconds
                }
                return $0.albumTitle.localizedCaseInsensitiveCompare($1.albumTitle) == .orderedAscending
            }
        }
    }

    private static func sortedAlbumsByTitle(_ albums: [AlbumGroup]) -> [AlbumGroup] {
        albums.sorted {
            let titleOrder = $0.albumTitle.localizedCaseInsensitiveCompare($1.albumTitle)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return $0.artistName.localizedCaseInsensitiveCompare($1.artistName) == .orderedAscending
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
            sortedTracksByTitle(tracks)
        case .artist:
            tracks.sorted {
                let artistOrder = $0.artistName.localizedCaseInsensitiveCompare($1.artistName)
                if artistOrder != .orderedSame {
                    return artistOrder == .orderedAscending
                }
                let albumOrder = $0.albumTitle.localizedCaseInsensitiveCompare($1.albumTitle)
                if albumOrder != .orderedSame {
                    return albumOrder == .orderedAscending
                }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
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
        case .recentlyModified:
            tracks.sorted { $0.fileModifiedAt > $1.fileModifiedAt }
        case .recentlyPlayed:
            // Songs never played keep the default (title) order after the played ones.
            PlayHistoryStore.sortedByRecentlyPlayed(sortedTracksByTitle(tracks)) {
                trackLastPlayedDates[$0.trackID]
            }
        case .duration:
            tracks.sorted {
                if $0.durationSeconds != $1.durationSeconds {
                    return $0.durationSeconds > $1.durationSeconds
                }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
    }

    private static func sortedTracksByTitle(_ tracks: [AudioTrackRecord]) -> [AudioTrackRecord] {
        tracks.sorted {
            let titleOrder = $0.title.localizedCaseInsensitiveCompare($1.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return $0.artistName.localizedCaseInsensitiveCompare($1.artistName) == .orderedAscending
        }
    }

    // MARK: - Playlists

    static func sortedPlaylists(
        _ playlists: [Playlist],
        by option: LibraryPlaylistSortOption,
    ) -> [Playlist] {
        switch option {
        case .name:
            playlists.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        case .trackCount:
            playlists.sorted {
                if $0.songs.count != $1.songs.count {
                    return $0.songs.count > $1.songs.count
                }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        case .duration:
            playlists.sorted {
                let d0 = $0.songs.reduce(0) { $0 + ($1.durationMillis ?? 0) }
                let d1 = $1.songs.reduce(0) { $0 + ($1.durationMillis ?? 0) }
                if d0 != d1 {
                    return d0 > d1
                }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        case .recentlyModified:
            playlists.sorted {
                if $0.updatedAt != $1.updatedAt {
                    return $0.updatedAt > $1.updatedAt
                }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        case .recentlyCreated:
            playlists.sorted {
                if $0.createdAt != $1.createdAt {
                    return $0.createdAt > $1.createdAt
                }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
    }
}
