//
//  CatalogRecords.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Opaque identity of one server and account. The app derives it from the
/// normalized server URL and the user name (a hash), so the cache never sees
/// either. Every stored row belongs to exactly one key.
public struct CatalogServerKey: Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public enum CatalogEntityState: Int, Sendable, Hashable {
    case present = 0
    /// The server answered Subsonic error 70 for this ID.
    case notFound = 1
}

public enum CatalogCompleteness: Sendable, Hashable {
    /// The track (or album) list came from a complete server answer.
    case complete
    /// Some of the list is known.
    case partial
    /// Only a stub was seen (search, a song's album, an artist's album list).
    case stub
}

/// One credited artist as the server named it. `id` is the server's artist
/// ID when it sent one.
public struct CatalogArtistCreditRecord: Sendable, Hashable, Codable {
    public let id: String?
    public let name: String

    public init(id: String?, name: String) {
        self.id = id
        self.name = name
    }
}

/// Covers are stored as server cover art IDs only: URLs carry the user name
/// and a token.
public struct CatalogAlbumRecord: Sendable, Hashable {
    public var albumID: String
    public var title: String
    public var artistName: String
    public var artistID: String?
    public var artists: [CatalogArtistCreditRecord]
    public var coverArtID: String?
    public var year: Int?
    public var genre: String?
    public var songCount: Int?
    public var durationSeconds: Int?
    public var sortName: String?

    public init(
        albumID: String,
        title: String,
        artistName: String,
        artistID: String? = nil,
        artists: [CatalogArtistCreditRecord] = [],
        coverArtID: String? = nil,
        year: Int? = nil,
        genre: String? = nil,
        songCount: Int? = nil,
        durationSeconds: Int? = nil,
        sortName: String? = nil,
    ) {
        self.albumID = albumID
        self.title = title
        self.artistName = artistName
        self.artistID = artistID
        self.artists = artists
        self.coverArtID = coverArtID
        self.year = year
        self.genre = genre
        self.songCount = songCount
        self.durationSeconds = durationSeconds
        self.sortName = sortName
    }
}

public struct CatalogSongRecord: Sendable, Hashable {
    public var songID: String
    public var title: String
    public var artistName: String
    public var artistID: String?
    public var artists: [CatalogArtistCreditRecord]
    public var albumID: String?
    public var albumTitle: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var durationSeconds: Int?
    public var year: Int?
    public var genre: String?
    public var coverArtID: String?

    public init(
        songID: String,
        title: String,
        artistName: String,
        artistID: String? = nil,
        artists: [CatalogArtistCreditRecord] = [],
        albumID: String? = nil,
        albumTitle: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        durationSeconds: Int? = nil,
        year: Int? = nil,
        genre: String? = nil,
        coverArtID: String? = nil,
    ) {
        self.songID = songID
        self.title = title
        self.artistName = artistName
        self.artistID = artistID
        self.artists = artists
        self.albumID = albumID
        self.albumTitle = albumTitle
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.durationSeconds = durationSeconds
        self.year = year
        self.genre = genre
        self.coverArtID = coverArtID
    }
}

public struct CatalogArtistRecord: Sendable, Hashable {
    public var artistID: String
    public var name: String
    public var coverArtID: String?
    public var albumCount: Int?
    public var sortName: String?

    public init(
        artistID: String,
        name: String,
        coverArtID: String? = nil,
        albumCount: Int? = nil,
        sortName: String? = nil,
    ) {
        self.artistID = artistID
        self.name = name
        self.coverArtID = coverArtID
        self.albumCount = albumCount
        self.sortName = sortName
    }
}

public struct CatalogCachedAlbum: Sendable, Hashable {
    public let record: CatalogAlbumRecord
    /// `ArtistIdentity.key(record.artistName)`.
    public let artistKey: String
    /// Stored order; only IDs whose song row is stored. Empty when only
    /// stubs were seen.
    public let trackIDs: [String]
    public let completeness: CatalogCompleteness
    public let state: CatalogEntityState
    /// When the last full answer (present or not found) was requested; nil
    /// when only stubs were seen.
    public let fetchedAt: Date?

    /// Whether an automatic refresh is due (`CatalogCachePolicy.staleAfter`).
    public func isStale(now: Date = Date()) -> Bool {
        CatalogCachePolicy.isStale(fetchedAt: fetchedAt, now: now)
    }
}

public struct CatalogCachedSong: Sendable, Hashable {
    public let record: CatalogSongRecord
    public let artistKey: String
    public let completeness: CatalogCompleteness
    public let state: CatalogEntityState
    public let fetchedAt: Date?

    public func isStale(now: Date = Date()) -> Bool {
        CatalogCachePolicy.isStale(fetchedAt: fetchedAt, now: now)
    }
}

public struct CatalogCachedArtist: Sendable, Hashable {
    public let record: CatalogArtistRecord
    public let artistKey: String
    /// The server's album list in stored order; only IDs whose album row is
    /// stored.
    public let albumIDs: [String]
    public let completeness: CatalogCompleteness
    public let state: CatalogEntityState
    public let fetchedAt: Date?

    public func isStale(now: Date = Date()) -> Bool {
        CatalogCachePolicy.isStale(fetchedAt: fetchedAt, now: now)
    }
}

/// An album with the stored song rows of its track list, read together.
public struct CatalogStoredAlbum: Sendable, Hashable {
    public let album: CatalogCachedAlbum
    /// Keyed by song ID; holds every ID in `album.trackIDs`.
    public let songs: [String: CatalogCachedSong]
}

/// An artist with the stored album rows of its album list.
public struct CatalogStoredArtist: Sendable, Hashable {
    public let artist: CatalogCachedArtist
    /// Keyed by album ID; holds every ID in `artist.albumIDs`.
    public let albums: [String: CatalogCachedAlbum]
}

/// Stored entities whose search text contains every term. Ranking and
/// highlighting belong to the search engine. Rows the server reported as
/// not found are left out.
public struct CatalogSearchCandidates: Sendable, Hashable {
    public let songs: [CatalogCachedSong]
    public let albums: [CatalogCachedAlbum]
    public let artists: [CatalogCachedArtist]

    public init(songs: [CatalogCachedSong] = [], albums: [CatalogCachedAlbum] = [], artists: [CatalogCachedArtist] = []) {
        self.songs = songs
        self.albums = albums
        self.artists = artists
    }

    public var isEmpty: Bool {
        songs.isEmpty && albums.isEmpty && artists.isEmpty
    }
}

/// What a store call did.
public enum CatalogWriteResult: Sendable, Hashable {
    /// Something stored changed.
    case written
    /// The answer matched what was stored (`accessed_at` aside).
    case unchanged
    /// The request started before the stored answer's, or before its server
    /// was removed (sign-out); nothing was written.
    case ignoredOlderAnswer
    /// The answer carried nothing usable (no ID, or an empty list where the
    /// store knows more); nothing was written.
    case ignoredEmptyAnswer
    /// The cache file could not be written. Stored data, if any, is intact
    /// or the file was reset because it was damaged.
    case unavailable
}

/// IDs the cache never removes for age or size: what the device can play
/// (local index) and what playlists name.
public struct CatalogProtectedIDs: Sendable, Hashable {
    public var albumIDs: Set<String>
    public var songIDs: Set<String>

    public init(albumIDs: Set<String> = [], songIDs: Set<String> = []) {
        self.albumIDs = albumIDs
        self.songIDs = songIDs
    }
}

/// Size bounds. Above a row cap, or above `maximumFileBytes`, the least
/// recently used rows that are not protected are deleted until every count
/// is below `trimFraction` of its cap.
public struct CatalogCacheLimits: Sendable, Hashable {
    public var maximumAlbums: Int
    public var maximumSongs: Int
    public var maximumArtists: Int
    public var maximumFileBytes: UInt64
    public var trimFraction: Double
    public var maximumServers: Int
    /// A server unused this long is deleted in full.
    public var serverRetention: TimeInterval
    /// A row not read this long, and not protected, is deleted.
    public var unusedRetention: TimeInterval
    /// A not-found row is deleted this long after the answer.
    public var notFoundRetention: TimeInterval
    /// `accessed_at` is rewritten only when older than this.
    public var accessTouchInterval: TimeInterval

    public init(
        maximumAlbums: Int = 5000,
        maximumSongs: Int = 50000,
        maximumArtists: Int = 5000,
        maximumFileBytes: UInt64 = 32 * 1024 * 1024,
        trimFraction: Double = 0.8,
        maximumServers: Int = 3,
        serverRetention: TimeInterval = 90 * 24 * 3600,
        unusedRetention: TimeInterval = 60 * 24 * 3600,
        notFoundRetention: TimeInterval = 7 * 24 * 3600,
        accessTouchInterval: TimeInterval = 6 * 3600,
    ) {
        self.maximumAlbums = maximumAlbums
        self.maximumSongs = maximumSongs
        self.maximumArtists = maximumArtists
        self.maximumFileBytes = maximumFileBytes
        self.trimFraction = trimFraction
        self.maximumServers = maximumServers
        self.serverRetention = serverRetention
        self.unusedRetention = unusedRetention
        self.notFoundRetention = notFoundRetention
        self.accessTouchInterval = accessTouchInterval
    }
}

/// Freshness rules shared by the cache and its callers. Stored data is
/// always shown at once, whatever its age; these only decide when to ask
/// the server again behind it.
public enum CatalogCachePolicy {
    /// An album, song or artist older than this is refreshed when opened.
    public static let staleAfter: TimeInterval = 15 * 60
    /// The least time between two automatic refreshes of one item. Pull to
    /// refresh ignores it.
    public static let minimumRefreshInterval: TimeInterval = 30

    public static func isStale(fetchedAt: Date?, now: Date = Date()) -> Bool {
        guard let fetchedAt else {
            return true
        }
        return now.timeIntervalSince(fetchedAt) > staleAfter
    }
}

/// Folds text for stored search matching. The app passes the same folding
/// its search engine uses; the cache only stores and compares the result.
public struct CatalogSearchTextFolding: Sendable {
    /// Bump when `fold` changes; stored text is then folded again.
    public let version: Int
    public let fold: @Sendable (String) -> String

    public init(version: Int, fold: @escaping @Sendable (String) -> String) {
        self.version = version
        self.fold = fold
    }
}
