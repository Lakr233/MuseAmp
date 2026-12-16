//
//  BrowseRows.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

// Index schema version 2. Everything here except `TrackSourceCreditsRow` and
// `RecoveredTrackRow` is derived from `tracks` and can be rebuilt from it.
//
// Every column has a default or is nullable: WCDB adds missing columns with
// ALTER TABLE at open, and an older build still writes `tracks` with
// INSERT OR REPLACE of its own 21 columns.

/// The derived columns of `tracks`. Bound to the same table as `TrackRow`,
/// which keeps reading and writing only the 21 columns older builds know.
struct TrackKeysRow: Codable, TableCodable, Equatable {
    static let tableName = TrackRow.tableName

    var trackID: String
    var titleSortKey: String
    var titleSection: String
    var artistSortKey: String
    var artistSection: String
    var albumSortKey: String
    var albumSection: String
    var creditKey: String
    var albumCreditKey: String
    /// Bit 0: the track credit has an unclear separator; bit 1: the album
    /// credit has one. Such credits are parsed again when the set of known
    /// credits changes.
    var creditFlags: Int
    var year: Int?
    var artworkCached: Bool
    /// Equals `DatabaseFormat.browseIndexVersion` when every derived value
    /// of the row and its `track_artists` rows are current. An older build's
    /// REPLACE resets it to 0.
    var keysVersion: Int

    enum CodingKeys: String, CodingTableKey {
        typealias Root = TrackKeysRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(trackID, isPrimary: true, isNotNull: true, isUnique: true)
            BindColumnConstraint(titleSortKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(titleSection, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistSortKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistSection, isNotNull: true, defaultTo: "")
            BindColumnConstraint(albumSortKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(albumSection, isNotNull: true, defaultTo: "")
            BindColumnConstraint(creditKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(albumCreditKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(creditFlags, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(artworkCached, isNotNull: true, defaultTo: false)
            BindColumnConstraint(keysVersion, isNotNull: true, defaultTo: 0)

            BindIndex(titleSortKey, trackID, namedWith: "_title_sort_index")
            BindIndex(artistSortKey, namedWith: "_artist_sort_index")
            BindIndex(albumSortKey, namedWith: "_album_sort_index")
            BindIndex(creditKey, namedWith: "_credit_index")
            BindIndex(albumCreditKey, namedWith: "_album_credit_index")
            BindIndex(keysVersion, namedWith: "_keys_version_index")
            BindIndex(creditFlags, namedWith: "_credit_flags_index")
        }

        case trackID = "track_id"
        case titleSortKey = "title_sort_key"
        case titleSection = "title_section"
        case artistSortKey = "artist_sort_key"
        case artistSection = "artist_section"
        case albumSortKey = "album_sort_key"
        case albumSection = "album_section"
        case creditKey = "credit_key"
        case albumCreditKey = "album_credit_key"
        case creditFlags = "credit_flags"
        case year
        case artworkCached = "artwork_cached"
        case keysVersion = "keys_version"
    }
}

/// `created_at` is not derived, so it gets an index of its own on the
/// table the older build owns.
struct TrackCreatedIndexRow: Codable, TableCodable {
    static let tableName = TrackRow.tableName

    var trackID: String
    var createdAt: Date

    enum CodingKeys: String, CodingTableKey {
        typealias Root = TrackCreatedIndexRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(trackID, isPrimary: true, isNotNull: true, isUnique: true)
            BindColumnConstraint(createdAt, isNotNull: true, defaultTo: 0)
            BindIndex(createdAt, namedWith: "_created_index")
        }

        case trackID = "track_id"
        case createdAt = "created_at"
    }
}

/// The source's own artist lists of a track (server `artists[]` and
/// `albumArtists[]`, joined with U+001F). Source data, not derived.
///
/// A table of its own rather than columns on `tracks`: an older build
/// replaces whole `tracks` rows, which would reset such columns, while it
/// never touches this table. A row whose track is gone is kept until the
/// next repair, so a track the older build deleted and downloaded again
/// keeps its credits.
struct TrackSourceCreditsRow: Codable, TableCodable, Equatable {
    static let tableName = "track_source_credits"

    var trackID: String
    var artistCredits: String?
    var albumArtistCredits: String?

    enum CodingKeys: String, CodingTableKey {
        typealias Root = TrackSourceCreditsRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(trackID, isPrimary: true, isNotNull: true, isUnique: true)
        }

        case trackID = "track_id"
        case artistCredits = "artist_credits"
        case albumArtistCredits = "album_artist_credits"
    }

    static let separator: Character = "\u{1F}"

    static func encode(_ names: [String]?) -> String? {
        guard let names else {
            return nil
        }
        let cleaned = names
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : cleaned.joined(separator: String(separator))
    }

    static func decode(_ text: String?) -> [String]? {
        guard let text, !text.isEmpty else {
            return nil
        }
        return text.split(separator: separator).map(String.init)
    }

    var artistNames: [String]? {
        Self.decode(artistCredits)
    }

    var albumArtistNames: [String]? {
        Self.decode(albumArtistCredits)
    }

    var isEmpty: Bool {
        artistCredits == nil && albumArtistCredits == nil
    }
}

/// Dates added read back from a damaged index that was set aside, so the
/// rebuild that follows keeps Recently Added. Emptied when the rebuild ends.
struct RecoveredTrackRow: Codable, TableCodable {
    static let tableName = "recovered_tracks"

    var trackID: String
    var createdAt: Date

    enum CodingKeys: String, CodingTableKey {
        typealias Root = RecoveredTrackRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(trackID, isPrimary: true, isNotNull: true, isUnique: true)
            BindColumnConstraint(createdAt, isNotNull: true, defaultTo: 0)
        }

        case trackID = "track_id"
        case createdAt = "created_at"
    }
}

struct AlbumRow: Codable, TableCodable, Equatable {
    static let tableName = "albums"

    var albumID: String
    var title: String
    var titleSortKey: String
    var titleSection: String
    var artistKind: Int
    /// The album artist as written (tag, or the one artist every track
    /// credits), "" when the tracks credit different artists or none.
    var artistName: String
    var taggedAlbumArtist: String?
    var artistSortKey: String
    var artistSection: String
    var trackCount: Int
    var discCount: Int
    var totalDurationSeconds: Double
    var totalSizeBytes: Int64
    var year: Int?
    var genreName: String?
    var artworkTrackID: String?
    var firstAddedAt: Date
    var latestAddedAt: Date
    var latestModifiedAt: Date
    var derivedVersion: Int

    enum CodingKeys: String, CodingTableKey {
        typealias Root = AlbumRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(albumID, isPrimary: true, isNotNull: true, isUnique: true)
            BindColumnConstraint(title, isNotNull: true, defaultTo: "")
            BindColumnConstraint(titleSortKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(titleSection, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistKind, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(artistName, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistSortKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistSection, isNotNull: true, defaultTo: "")
            BindColumnConstraint(trackCount, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(discCount, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(totalDurationSeconds, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(totalSizeBytes, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(firstAddedAt, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(latestAddedAt, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(latestModifiedAt, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(derivedVersion, isNotNull: true, defaultTo: 0)

            BindIndex(titleSortKey, albumID, namedWith: "_title_sort_index")
            BindIndex(artistSortKey, titleSortKey, namedWith: "_artist_sort_index")
            BindIndex(latestAddedAt, namedWith: "_added_index")
        }

        case albumID = "album_id"
        case title
        case titleSortKey = "title_sort_key"
        case titleSection = "title_section"
        case artistKind = "artist_kind"
        case artistName = "artist_name"
        case taggedAlbumArtist = "tagged_album_artist"
        case artistSortKey = "artist_sort_key"
        case artistSection = "artist_section"
        case trackCount = "track_count"
        case discCount = "disc_count"
        case totalDurationSeconds = "total_duration_seconds"
        case totalSizeBytes = "total_size_bytes"
        case year
        case genreName = "genre_name"
        case artworkTrackID = "artwork_track_id"
        case firstAddedAt = "first_added_at"
        case latestAddedAt = "latest_added_at"
        case latestModifiedAt = "latest_modified_at"
        case derivedVersion = "derived_version"
    }
}

/// Owners of an album, from its album-artist credit: role 1 (main) and 3
/// (a known piece of a combined credit kept whole).
struct AlbumArtistRow: Codable, TableCodable, Hashable {
    static let tableName = "album_artists"

    var albumID: String
    var role: Int
    var position: Int
    var artistKey: String
    var displayName: String

    enum CodingKeys: String, CodingTableKey {
        typealias Root = AlbumArtistRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindMultiPrimary(albumID, role, position)
            BindColumnConstraint(albumID, isNotNull: true, defaultTo: "")
            BindColumnConstraint(role, isNotNull: true, defaultTo: 1)
            BindColumnConstraint(position, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(artistKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(displayName, isNotNull: true, defaultTo: "")
            BindIndex(artistKey, role, albumID, namedWith: "_artist_index")
        }

        case albumID = "album_id"
        case role
        case position
        case artistKey = "artist_key"
        case displayName = "display_name"
    }
}

/// The track-to-artist relation: role 1 main, 2 guest, 3 also-on.
struct TrackArtistRow: Codable, TableCodable, Hashable {
    static let tableName = "track_artists"

    var trackID: String
    var role: Int
    var position: Int
    var artistKey: String
    var displayName: String

    enum CodingKeys: String, CodingTableKey {
        typealias Root = TrackArtistRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindMultiPrimary(trackID, role, position)
            BindColumnConstraint(trackID, isNotNull: true, defaultTo: "")
            BindColumnConstraint(role, isNotNull: true, defaultTo: 1)
            BindColumnConstraint(position, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(artistKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(displayName, isNotNull: true, defaultTo: "")
            BindIndex(artistKey, role, trackID, namedWith: "_artist_index")
        }

        case trackID = "track_id"
        case role
        case position
        case artistKey = "artist_key"
        case displayName = "display_name"
    }

    var credit: ArtistCredit {
        ArtistCredit(
            key: artistKey,
            name: displayName,
            role: ArtistCreditRole(rawValue: role) ?? .main,
            position: position,
        )
    }
}

struct ArtistRow: Codable, TableCodable, Equatable {
    static let tableName = "artists"

    var artistKey: String
    var name: String
    var kind: Int
    var sortKey: String
    var section: String
    var isListed: Bool
    var albumCount: Int
    var appearsOnCount: Int
    var songCount: Int
    var guestSongCount: Int
    var artworkTrackID: String?
    var latestAddedAt: Date
    var derivedVersion: Int

    enum CodingKeys: String, CodingTableKey {
        typealias Root = ArtistRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(artistKey, isPrimary: true, isNotNull: true, isUnique: true)
            BindColumnConstraint(name, isNotNull: true, defaultTo: "")
            BindColumnConstraint(kind, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(sortKey, isNotNull: true, defaultTo: "")
            BindColumnConstraint(section, isNotNull: true, defaultTo: "")
            BindColumnConstraint(isListed, isNotNull: true, defaultTo: false)
            BindColumnConstraint(albumCount, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(appearsOnCount, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(songCount, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(guestSongCount, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(latestAddedAt, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(derivedVersion, isNotNull: true, defaultTo: 0)

            BindIndex(isListed, sortKey, namedWith: "_listed_sort_index")
            BindIndex(isListed, latestAddedAt, namedWith: "_listed_added_index")
            BindIndex(isListed, songCount, namedWith: "_listed_count_index")
        }

        case artistKey = "artist_key"
        case name
        case kind
        case sortKey = "sort_key"
        case section
        case isListed = "is_listed"
        case albumCount = "album_count"
        case appearsOnCount = "appears_on_count"
        case songCount = "song_count"
        case guestSongCount = "guest_song_count"
        case artworkTrackID = "artwork_track_id"
        case latestAddedAt = "latest_added_at"
        case derivedVersion = "derived_version"
    }

    func toModel() -> LibraryArtist {
        LibraryArtist(
            key: artistKey,
            name: name,
            kind: ArtistKind(rawValue: kind) ?? .artist,
            isListed: isListed,
            albumCount: albumCount,
            appearsOnCount: appearsOnCount,
            songCount: songCount,
            guestSongCount: guestSongCount,
            artworkTrackID: artworkTrackID,
            latestAddedAt: latestAddedAt.timeIntervalSince1970 > 0 ? latestAddedAt : nil,
        )
    }
}
