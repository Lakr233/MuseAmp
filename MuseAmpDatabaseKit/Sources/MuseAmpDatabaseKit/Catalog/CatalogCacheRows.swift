//
//  CatalogCacheRows.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

// Every table puts `server_key` first in its primary key, so two catalogs
// never mix. Times are seconds since 1970. Covers are cover art IDs only.

struct CatalogAlbumRow: Codable, TableCodable, Equatable {
    static let tableName = "catalog_albums"

    var serverKey: String
    var albumID: String
    var title: String
    var artistName: String
    var artistID: String?
    var artistKey: String
    var artistsJSON: String?
    var coverArtID: String?
    var year: Int?
    var genre: String?
    var songCount: Int?
    var durationSeconds: Int?
    var sortName: String?
    var isComplete: Bool
    var state: Int
    var fetchedAt: Double?
    var stubSeenAt: Double?
    var accessedAt: Double
    var searchText: String?

    enum CodingKeys: String, CodingTableKey {
        typealias Root = CatalogAlbumRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindMultiPrimary(serverKey, albumID)
            BindColumnConstraint(serverKey, isNotNull: true)
            BindColumnConstraint(albumID, isNotNull: true)
            BindColumnConstraint(title, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistName, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(isComplete, isNotNull: true, defaultTo: false)
            BindColumnConstraint(state, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(accessedAt, isNotNull: true, defaultTo: 0)
            BindIndex(serverKey, artistKey, namedWith: "_server_artist_key_index")
            BindIndex(serverKey, accessedAt, namedWith: "_server_accessed_index")
        }

        case serverKey = "server_key"
        case albumID = "album_id"
        case title
        case artistName = "artist_name"
        case artistID = "artist_id"
        case artistKey = "artist_key"
        case artistsJSON = "artists_json"
        case coverArtID = "cover_art_id"
        case year
        case genre
        case songCount = "song_count"
        case durationSeconds = "duration_seconds"
        case sortName = "sort_name"
        case isComplete = "is_complete"
        case state
        case fetchedAt = "fetched_at"
        case stubSeenAt = "stub_seen_at"
        case accessedAt = "accessed_at"
        case searchText = "search_text"
    }
}

/// One position of an album's track list.
struct CatalogAlbumTrackRow: Codable, TableCodable, Equatable {
    static let tableName = "catalog_album_tracks"

    var serverKey: String
    var albumID: String
    var position: Int
    var songID: String

    enum CodingKeys: String, CodingTableKey {
        typealias Root = CatalogAlbumTrackRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindMultiPrimary(serverKey, albumID, position)
            BindColumnConstraint(serverKey, isNotNull: true)
            BindColumnConstraint(albumID, isNotNull: true)
            BindColumnConstraint(position, isNotNull: true)
            BindColumnConstraint(songID, isNotNull: true)
            BindIndex(serverKey, songID, namedWith: "_server_song_index")
        }

        case serverKey = "server_key"
        case albumID = "album_id"
        case position
        case songID = "song_id"
    }
}

/// Every artist key an album is credited to (the whole credit and each main
/// credit), so a server album shows on each owner's page.
struct CatalogAlbumArtistKeyRow: Codable, TableCodable, Equatable {
    static let tableName = "catalog_album_artist_keys"

    var serverKey: String
    var artistKey: String
    var albumID: String

    enum CodingKeys: String, CodingTableKey {
        typealias Root = CatalogAlbumArtistKeyRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindMultiPrimary(serverKey, artistKey, albumID)
            BindColumnConstraint(serverKey, isNotNull: true)
            BindColumnConstraint(artistKey, isNotNull: true)
            BindColumnConstraint(albumID, isNotNull: true)
            BindIndex(serverKey, albumID, namedWith: "_server_album_index")
        }

        case serverKey = "server_key"
        case artistKey = "artist_key"
        case albumID = "album_id"
    }
}

struct CatalogSongRow: Codable, TableCodable, Equatable {
    static let tableName = "catalog_songs"

    var serverKey: String
    var songID: String
    var title: String
    var artistName: String
    var artistID: String?
    var artistKey: String
    var artistsJSON: String?
    var albumID: String?
    var albumTitle: String?
    var trackNumber: Int?
    var discNumber: Int?
    var durationSeconds: Int?
    var year: Int?
    var genre: String?
    var coverArtID: String?
    var state: Int
    var fetchedAt: Double?
    var stubSeenAt: Double?
    var accessedAt: Double
    var searchText: String?

    enum CodingKeys: String, CodingTableKey {
        typealias Root = CatalogSongRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindMultiPrimary(serverKey, songID)
            BindColumnConstraint(serverKey, isNotNull: true)
            BindColumnConstraint(songID, isNotNull: true)
            BindColumnConstraint(title, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistName, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(state, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(accessedAt, isNotNull: true, defaultTo: 0)
            BindIndex(serverKey, albumID, namedWith: "_server_album_index")
            BindIndex(serverKey, accessedAt, namedWith: "_server_accessed_index")
        }

        case serverKey = "server_key"
        case songID = "song_id"
        case title
        case artistName = "artist_name"
        case artistID = "artist_id"
        case artistKey = "artist_key"
        case artistsJSON = "artists_json"
        case albumID = "album_id"
        case albumTitle = "album_title"
        case trackNumber = "track_number"
        case discNumber = "disc_number"
        case durationSeconds = "duration_seconds"
        case year
        case genre
        case coverArtID = "cover_art_id"
        case state
        case fetchedAt = "fetched_at"
        case stubSeenAt = "stub_seen_at"
        case accessedAt = "accessed_at"
        case searchText = "search_text"
    }
}

struct CatalogArtistRow: Codable, TableCodable, Equatable {
    static let tableName = "catalog_artists"

    var serverKey: String
    var artistID: String
    var name: String
    var artistKey: String
    var coverArtID: String?
    var albumCount: Int?
    var sortName: String?
    var isComplete: Bool
    var state: Int
    var fetchedAt: Double?
    var stubSeenAt: Double?
    var accessedAt: Double
    var searchText: String?

    enum CodingKeys: String, CodingTableKey {
        typealias Root = CatalogArtistRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindMultiPrimary(serverKey, artistID)
            BindColumnConstraint(serverKey, isNotNull: true)
            BindColumnConstraint(artistID, isNotNull: true)
            BindColumnConstraint(name, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(isComplete, isNotNull: true, defaultTo: false)
            BindColumnConstraint(state, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(accessedAt, isNotNull: true, defaultTo: 0)
            BindIndex(serverKey, artistKey, namedWith: "_server_artist_key_index")
            BindIndex(serverKey, accessedAt, namedWith: "_server_accessed_index")
        }

        case serverKey = "server_key"
        case artistID = "artist_id"
        case name
        case artistKey = "artist_key"
        case coverArtID = "cover_art_id"
        case albumCount = "album_count"
        case sortName = "sort_name"
        case isComplete = "is_complete"
        case state
        case fetchedAt = "fetched_at"
        case stubSeenAt = "stub_seen_at"
        case accessedAt = "accessed_at"
        case searchText = "search_text"
    }
}

/// One position of an artist's album list (from `getArtist`).
struct CatalogArtistAlbumRow: Codable, TableCodable, Equatable {
    static let tableName = "catalog_artist_albums"

    var serverKey: String
    var artistID: String
    var position: Int
    var albumID: String

    enum CodingKeys: String, CodingTableKey {
        typealias Root = CatalogArtistAlbumRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindMultiPrimary(serverKey, artistID, position)
            BindColumnConstraint(serverKey, isNotNull: true)
            BindColumnConstraint(artistID, isNotNull: true)
            BindColumnConstraint(position, isNotNull: true)
            BindColumnConstraint(albumID, isNotNull: true)
        }

        case serverKey = "server_key"
        case artistID = "artist_id"
        case position
        case albumID = "album_id"
    }
}

struct CatalogServerRow: Codable, TableCodable, Equatable {
    static let tableName = "catalog_servers"

    var serverKey: String
    var lastUsedAt: Double

    enum CodingKeys: String, CodingTableKey {
        typealias Root = CatalogServerRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(serverKey, isPrimary: true, isNotNull: true, isUnique: true)
            BindColumnConstraint(lastUsedAt, isNotNull: true, defaultTo: 0)
        }

        case serverKey = "server_key"
        case lastUsedAt = "last_used_at"
    }
}
