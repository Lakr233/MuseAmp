//
//  BrowseIndexTestSupport.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
@preconcurrency import WCDBSwift

/// Database files a released build wrote, kept as test resources.
enum LibraryFixture: String {
    /// Written by origin/main (e31c6d2, schema 1): 157 tracks in 28 albums,
    /// playlists and download jobs.
    case v1 = "LibraryV1"
    /// The v1 fixture opened by schema 2, one credited track added, then
    /// written by the origin/main build again: stamps reset, three rows
    /// REPLACEd, two deleted.
    case v2DowngradedByV1 = "LibraryV2DowngradedByV1"

    var directory: URL {
        get throws {
            guard let url = Bundle.module.url(forResource: "Fixtures/\(rawValue)", withExtension: nil) else {
                throw CocoaError(.fileNoSuchFile)
            }
            return url
        }
    }

    /// Copies the fixture's database files into a library. The library is
    /// one this build wrote, not one restored from a backup, so opening it
    /// does not check its rows against song files the fixture lacks.
    func install(into paths: LibraryPaths) throws {
        try FileManager.default.createDirectory(at: paths.databaseDirectory, withIntermediateDirectories: true)
        for name in ["library_index.sqlite", "library_state.sqlite"] {
            let target = paths.databaseDirectory.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: directory.appendingPathComponent(name), to: target)
        }
        paths.finishRestoreCheck()
    }
}

/// The schema 1 track row, frozen at origin/main. Writing it is what an
/// older build does to a schema 2 file.
struct FrozenV1TrackRow: Codable, TableCodable, Equatable {
    static let tableName = "tracks"

    var trackID: String
    var albumID: String
    var fileExtension: String
    var relativePath: String
    var fileSizeBytes: Int64
    var fileModifiedAt: Date
    var durationSeconds: Double
    var title: String
    var artistName: String
    var albumTitle: String
    var albumArtistName: String?
    var trackNumber: Int?
    var discNumber: Int?
    var genreName: String?
    var composerName: String?
    var releaseDate: String?
    var hasEmbeddedLyrics: Bool
    var hasEmbeddedArtwork: Bool
    var sourceKind: String
    var createdAt: Date
    var updatedAt: Date

    enum CodingKeys: String, CodingTableKey {
        typealias Root = FrozenV1TrackRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(trackID, isPrimary: true, isNotNull: true, isUnique: true)
            BindColumnConstraint(albumID, isNotNull: true, defaultTo: "")
            BindColumnConstraint(fileExtension, isNotNull: true, defaultTo: "")
            BindColumnConstraint(relativePath, isNotNull: true, isUnique: true, defaultTo: "")
            BindColumnConstraint(fileSizeBytes, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(fileModifiedAt, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(durationSeconds, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(title, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistName, isNotNull: true, defaultTo: "")
            BindColumnConstraint(albumTitle, isNotNull: true, defaultTo: "")
            BindColumnConstraint(hasEmbeddedLyrics, isNotNull: true, defaultTo: false)
            BindColumnConstraint(hasEmbeddedArtwork, isNotNull: true, defaultTo: false)
            BindColumnConstraint(sourceKind, isNotNull: true, defaultTo: TrackSourceKind.unknown.rawValue)
            BindColumnConstraint(createdAt, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(updatedAt, isNotNull: true, defaultTo: 0)

            BindIndex(relativePath, namedWith: "_relative_path_index")
            BindIndex(albumID, namedWith: "_album_id_index")
            BindIndex(artistName, namedWith: "_artist_name_index")
            BindIndex(albumTitle, namedWith: "_album_title_index")
            BindIndex(updatedAt, namedWith: "_updated_at_index")
        }

        case trackID = "track_id"
        case albumID = "album_id"
        case fileExtension = "file_extension"
        case relativePath = "relative_path"
        case fileSizeBytes = "file_size_bytes"
        case fileModifiedAt = "file_modified_at"
        case durationSeconds = "duration_seconds"
        case title
        case artistName = "artist_name"
        case albumTitle = "album_title"
        case albumArtistName = "album_artist_name"
        case trackNumber = "track_number"
        case discNumber = "disc_number"
        case genreName = "genre_name"
        case composerName = "composer_name"
        case releaseDate = "release_date"
        case hasEmbeddedLyrics = "has_embedded_lyrics"
        case hasEmbeddedArtwork = "has_embedded_artwork"
        case sourceKind = "source_kind"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// What an origin/main build does to the index file when it opens it and
/// writes: it creates its tables (a no-op), stamps schema and format 1,
/// then REPLACEs and deletes track rows without touching the new tables.
struct OlderBuildSimulator {
    let url: URL

    func open(_ body: (WCDBSwift.Database) throws -> Void) throws {
        let database = WCDBSwift.Database(at: url.path)
        defer { database.close() }
        try database.createTable(FrozenV1TrackRow.tableName, of: FrozenV1TrackRow.self)
        try database.insertOrReplace(
            [MetaRow(key: "schema_version", value: "1"), MetaRow(key: "format_version", value: "1")],
            intoTable: IndexStore.metaTableName,
        )
        try body(database)
    }

    func rows(_ database: WCDBSwift.Database) throws -> [FrozenV1TrackRow] {
        try database.getObjects(fromTable: FrozenV1TrackRow.tableName, orderBy: [FrozenV1TrackRow.Properties.trackID.order(.ascending)])
    }
}

/// Every derived row of the browse index, in a stable order.
struct BrowseSnapshot: Equatable, CustomStringConvertible {
    var keys: [TrackKeysRow]
    var credits: [TrackArtistRow]
    var albums: [AlbumRow]
    var owners: [AlbumArtistRow]
    var artists: [ArtistRow]

    init(_ store: IndexStore) throws {
        let database = store.database
        keys = try database.getObjects(
            on: TrackKeysRow.Properties.all,
            fromTable: TrackRow.tableName,
            orderBy: [TrackRow.Properties.trackID.order(.ascending)],
        )
        let creditRows: [TrackArtistRow] = try database.getObjects(fromTable: TrackArtistRow.tableName)
        credits = creditRows.sorted { ($0.trackID, $0.role, $0.position) < ($1.trackID, $1.role, $1.position) }
        albums = try database.getObjects(fromTable: AlbumRow.tableName, orderBy: [AlbumRow.Properties.albumID.order(.ascending)])
        let ownerRows: [AlbumArtistRow] = try database.getObjects(fromTable: AlbumArtistRow.tableName)
        owners = ownerRows.sorted { ($0.albumID, $0.role, $0.position) < ($1.albumID, $1.role, $1.position) }
        artists = try database.getObjects(fromTable: ArtistRow.tableName, orderBy: [ArtistRow.Properties.artistKey.order(.ascending)])
    }

    /// The first difference, for a readable failure.
    func difference(from other: BrowseSnapshot) -> String? {
        func first<T: Equatable>(_ name: String, _ lhs: [T], _ rhs: [T]) -> String? {
            guard lhs != rhs else {
                return nil
            }
            if lhs.count != rhs.count {
                return "\(name): \(lhs.count) rows vs \(rhs.count)"
            }
            for (left, right) in zip(lhs, rhs) where left != right {
                return "\(name): \(left) vs \(right)"
            }
            return "\(name) differs"
        }
        return first("keys", keys, other.keys)
            ?? first("credits", credits, other.credits)
            ?? first("albums", albums, other.albums)
            ?? first("owners", owners, other.owners)
            ?? first("artists", artists, other.artists)
    }

    var description: String {
        "keys=\(keys.count) credits=\(credits.count) albums=\(albums.count) owners=\(owners.count) artists=\(artists.count)"
    }
}

extension DatabaseManager {
    var testIndexStore: IndexStore {
        get throws {
            try requireIndexStore()
        }
    }

    /// Derives everything again from the track rows alone and returns the
    /// result, leaving the index as a full rebuild leaves it.
    @DatabaseActor
    func fullRebuildSnapshot() async throws -> BrowseSnapshot {
        let store = try testIndexStore
        try store.setMeta(BrowseIndexMeta.State.pendingFull.rawValue, for: BrowseIndexMeta.stateKey)
        try await maintainBrowseIndexIfNeeded()
        return try BrowseSnapshot(store)
    }
}

extension DatabaseIntegrityFixture {
    /// The track rows of the installed index file, read the way an older
    /// build reads them.
    func frozenRows() throws -> [FrozenV1TrackRow] {
        let database = WCDBSwift.Database(at: paths.indexDatabaseURL.path)
        defer { database.close() }
        return try database.getObjects(
            fromTable: FrozenV1TrackRow.tableName,
            orderBy: [FrozenV1TrackRow.Properties.trackID.order(.ascending)],
        )
    }

    /// Creates the audio file of every row and makes inspection return the
    /// row's tags, so a rebuild from the files reproduces the library.
    func createAudioFiles(for rows: [FrozenV1TrackRow]) async throws {
        for row in rows {
            _ = try createLibraryAudioFile(relativePath: row.relativePath)
            await setInspectionMetadata(ImportedTrackMetadata(
                trackID: row.trackID,
                albumID: row.albumID,
                title: row.title,
                artistName: row.artistName,
                albumTitle: row.albumTitle,
                albumArtistName: row.albumArtistName,
                durationSeconds: row.durationSeconds,
                trackNumber: row.trackNumber,
                discNumber: row.discNumber,
                genreName: row.genreName,
                composerName: row.composerName,
                releaseDate: row.releaseDate,
                sourceKind: TrackSourceKind(rawValue: row.sourceKind) ?? .unknown,
            ))
        }
    }

    /// Overwrites one page of a database file with garbage.
    func corruptPage(of url: URL, rootOf objectName: String) throws {
        let database = WCDBSwift.Database(at: url.path)
        let pageSize = try database.getValue(on: Column(named: "page_size"), fromTable: "pragma_page_size()").intValue
        let rootPage = try database.getValue(
            on: Column(named: "rootpage"),
            fromTable: "sqlite_master",
            where: Column(named: "name") == objectName,
        ).intValue
        database.close()
        guard pageSize > 0, rootPage > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64((rootPage - 1) * pageSize))
        try handle.write(contentsOf: Data(repeating: 0xA5, count: pageSize))
    }

    /// Overwrites the file header, so SQLite no longer sees a database.
    func corruptHeader(of url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(repeating: 0x5A, count: 100))
    }

    var recoveredDirectory: URL {
        paths.databaseDirectory.appendingPathComponent("Recovered", isDirectory: true)
    }

    func recoveredFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: recoveredDirectory.path)) ?? []).sorted()
    }
}
