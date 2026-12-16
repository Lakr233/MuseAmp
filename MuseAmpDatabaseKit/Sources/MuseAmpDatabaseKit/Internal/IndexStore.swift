//
//  IndexStore.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
@preconcurrency import WCDBSwift

/// The columns needed to find a track's file and its size.
struct TrackFileRow {
    let trackID: String
    let relativePath: String
    let sizeBytes: Int64
}

struct IndexStore {
    private static let metaTableName = "index_meta"

    private let database: WCDBSwift.Database
    private let logger: DatabaseLogger

    init(databaseURL: URL, logger: DatabaseLogger) throws {
        database = WCDBSwift.Database(at: databaseURL.path)
        self.logger = logger
        try createTablesIfNeeded()
    }

    private func createTablesIfNeeded() throws {
        try database.create(table: TrackRow.tableName, of: TrackRow.self)
        try database.create(table: Self.metaTableName, of: MetaRow.self)
    }

    func schemaVersion() throws -> Int? {
        try database.metaInt(in: Self.metaTableName, for: "schema_version")
    }

    func formatVersion() throws -> Int? {
        try database.metaInt(in: Self.metaTableName, for: "format_version")
    }

    func setSchemaVersions(schema: Int, format: Int) throws {
        try database.setMetaValue(String(schema), in: Self.metaTableName, for: "schema_version")
        try database.setMetaValue(String(format), in: Self.metaTableName, for: "format_version")
    }

    func allTracks() throws -> [AudioTrackRecord] {
        let rows: [TrackRow] = try database.getObjects(
            fromTable: TrackRow.tableName,
            orderBy: [TrackRow.Properties.artistName.order(.ascending), TrackRow.Properties.title.order(.ascending)],
        )
        return rows.map { $0.toModel() }
    }

    func track(byID trackID: String) throws -> AudioTrackRecord? {
        let row: TrackRow? = try database.getObject(
            fromTable: TrackRow.tableName,
            where: TrackRow.Properties.trackID == trackID,
        )
        return row?.toModel()
    }

    /// The album's tracks in album order. Sorted here rather than in SQL,
    /// which would put tracks without a number first.
    func tracks(inAlbumID albumID: String) throws -> [AudioTrackRecord] {
        let rows: [TrackRow] = try database.getObjects(
            fromTable: TrackRow.tableName,
            where: TrackRow.Properties.albumID == albumID,
        )
        return rows.map { $0.toModel() }.sortedInAlbumOrder()
    }

    func listAlbums(artworkFileExists: (String) -> Bool) throws -> [AlbumGroup] {
        let grouped = try Dictionary(grouping: allTracks(), by: \.albumID)
        return grouped.values.compactMap { tracks in
            AlbumGroup.make(fromTracks: tracks, artworkFileExists: artworkFileExists)
        }
        .sorted {
            if $0.artistName == $1.artistName {
                return $0.albumTitle < $1.albumTitle
            }
            return $0.artistName < $1.artistName
        }
    }

    /// One album built from its tracks with the same rules as `listAlbums`,
    /// or nil when the library holds no track of it.
    func album(albumID: String, artworkFileExists: (String) -> Bool) throws -> AlbumGroup? {
        let rows: [TrackRow] = try database.getObjects(
            fromTable: TrackRow.tableName,
            where: TrackRow.Properties.albumID == albumID,
            orderBy: [TrackRow.Properties.artistName.order(.ascending), TrackRow.Properties.title.order(.ascending)],
        )
        return AlbumGroup.make(fromTracks: rows.map { $0.toModel() }, artworkFileExists: artworkFileExists)
    }

    // MARK: - Narrow and batch reads

    /// Rows for these track IDs, keyed by ID. IDs without a row are absent.
    func tracks(byIDs trackIDs: some Collection<String>) throws -> [String: AudioTrackRecord] {
        var result: [String: AudioTrackRecord] = [:]
        result.reserveCapacity(trackIDs.count)
        for chunk in QueryChunking.chunks(of: trackIDs) {
            let rows: [TrackRow] = try database.getObjects(
                fromTable: TrackRow.tableName,
                where: TrackRow.Properties.trackID.in(chunk),
            )
            for row in rows {
                result[row.trackID] = row.toModel()
            }
        }
        return result
    }

    /// `relative_path` for these track IDs. IDs without a row are absent.
    func relativePaths(forTrackIDs trackIDs: some Collection<String>) throws -> [String: String] {
        var result: [String: String] = [:]
        result.reserveCapacity(trackIDs.count)
        for chunk in QueryChunking.chunks(of: trackIDs) {
            let rows = try database.getRows(
                on: [TrackRow.Properties.trackID, TrackRow.Properties.relativePath],
                fromTable: TrackRow.tableName,
                where: TrackRow.Properties.trackID.in(chunk),
            )
            for row in rows where row.count == 2 {
                result[row[0].stringValue] = row[1].stringValue
            }
        }
        return result
    }

    /// `track_id`, `relative_path` and `file_size_bytes` for these track IDs,
    /// or for every track when `trackIDs` is nil.
    func fileRows(forTrackIDs trackIDs: [String]?) throws -> [TrackFileRow] {
        let columns: [any ResultColumnConvertible] = [
            TrackRow.Properties.trackID,
            TrackRow.Properties.relativePath,
            TrackRow.Properties.fileSizeBytes,
        ]
        var rows: MultiRowsValue = []
        if let trackIDs {
            for chunk in QueryChunking.chunks(of: trackIDs) {
                try rows += database.getRows(
                    on: columns,
                    fromTable: TrackRow.tableName,
                    where: TrackRow.Properties.trackID.in(chunk),
                )
            }
        } else {
            rows = try database.getRows(on: columns, fromTable: TrackRow.tableName)
        }
        return rows.compactMap { row in
            guard row.count == 3 else {
                return nil
            }
            return TrackFileRow(trackID: row[0].stringValue, relativePath: row[1].stringValue, sizeBytes: row[2].int64Value)
        }
    }

    func trackCount() throws -> Int {
        try database.getValue(
            on: TrackRow.Properties.trackID.count(),
            fromTable: TrackRow.tableName,
        ).intValue
    }

    func allTrackTitles() throws -> [String] {
        try database.getColumn(
            on: TrackRow.Properties.title,
            fromTable: TrackRow.tableName,
        ).map(\.stringValue)
    }

    func trackSnapshotByRelativePath() throws -> [String: AudioTrackRecord] {
        try Dictionary(uniqueKeysWithValues: allTracks().map { ($0.relativePath, $0) })
    }

    func trackIDs() throws -> Set<String> {
        try Set(database.getColumn(on: TrackRow.Properties.trackID, fromTable: TrackRow.tableName).map(\.stringValue))
    }

    func allTrackRelativePaths() throws -> [String: String] {
        let rows = try database.getRows(
            on: [TrackRow.Properties.trackID, TrackRow.Properties.relativePath],
            fromTable: TrackRow.tableName,
        )
        var result: [String: String] = [:]
        result.reserveCapacity(rows.count)
        for row in rows where row.count == 2 {
            result[row[0].stringValue] = row[1].stringValue
        }
        return result
    }

    func upsertTracks(_ records: [AudioTrackRecord]) throws {
        guard !records.isEmpty else {
            return
        }

        try database.run(transaction: { _ in
            for record in records {
                try database.insertOrReplace(TrackRow(from: record), intoTable: TrackRow.tableName)
            }
        })
        logger.info("IndexStore", "upsertTracks count=\(records.count)")
    }

    /// Writes each tag only into a column that is still empty, so a row
    /// deleted or re-indexed in the meantime is neither recreated nor
    /// overwritten.
    func fillMissingTags(_ tagsByTrackID: [String: TrackTags]) throws {
        guard !tagsByTrackID.isEmpty else {
            return
        }

        try database.run(transaction: { _ in
            for (trackID, tags) in tagsByTrackID {
                if let albumArtistName = tags.albumArtistName {
                    try updateColumn(.albumArtistName, to: albumArtistName, where: TrackRow.Properties.trackID == trackID && TrackRow.Properties.albumArtistName.isNull())
                }
                if let trackNumber = tags.trackNumber {
                    try updateColumn(.trackNumber, to: trackNumber, where: TrackRow.Properties.trackID == trackID && TrackRow.Properties.trackNumber.isNull())
                }
                if let discNumber = tags.discNumber {
                    try updateColumn(.discNumber, to: discNumber, where: TrackRow.Properties.trackID == trackID && TrackRow.Properties.discNumber.isNull())
                }
            }
        })
        logger.info("IndexStore", "fillMissingTags count=\(tagsByTrackID.count)")
    }

    /// Replaces a track or disc number only while the row still holds the
    /// stale value it was read with, so a row changed in the meantime is left
    /// alone.
    func repairNumbers(_ repairs: [String: TrackNumberRepair]) throws {
        guard !repairs.isEmpty else {
            return
        }

        try database.run(transaction: { _ in
            for (trackID, repair) in repairs {
                if let change = repair.track {
                    try updateColumn(.trackNumber, to: change.position, where: TrackRow.Properties.trackID == trackID && TrackRow.Properties.trackNumber == change.stale)
                }
                if let change = repair.disc {
                    try updateColumn(.discNumber, to: change.position, where: TrackRow.Properties.trackID == trackID && TrackRow.Properties.discNumber == change.stale)
                }
            }
        })
        logger.info("IndexStore", "repairNumbers count=\(repairs.count)")
    }

    /// The tag backfill version this index has completed (see
    /// `DatabaseManager.tagBackfillVersion`). Version 1 was stored under its
    /// own key.
    func tagBackfillVersion() throws -> Int {
        if let version = try database.metaInt(in: Self.metaTableName, for: "tag_backfill_version") {
            return version
        }
        return try database.metaString(in: Self.metaTableName, for: "album_artist_backfill_version") == "1" ? 1 : 0
    }

    func setTagBackfillVersion(_ version: Int) throws {
        try database.setMetaValue(String(version), in: Self.metaTableName, for: "tag_backfill_version")
    }

    private func updateColumn(
        _ column: TrackRow.Properties,
        to value: any ColumnEncodable,
        where condition: any ExpressionConvertible,
    ) throws {
        let row: [(any ColumnEncodable)?] = [value]
        try database.update(
            table: TrackRow.tableName,
            on: column,
            with: row,
            where: condition,
        )
    }

    func deleteTracks(relativePaths: [String]) throws {
        guard !relativePaths.isEmpty else {
            return
        }

        try database.run(transaction: { _ in
            for relativePath in relativePaths {
                try database.delete(
                    fromTable: TrackRow.tableName,
                    where: TrackRow.Properties.relativePath == relativePath,
                )
            }
        })
        logger.info("IndexStore", "deleteTracks count=\(relativePaths.count)")
    }

    func deleteTrack(trackID: String) throws {
        try database.delete(
            fromTable: TrackRow.tableName,
            where: TrackRow.Properties.trackID == trackID,
        )
    }

    /// Deletes these rows in one transaction.
    func deleteTracks(trackIDs: some Collection<String>) throws {
        let chunks = QueryChunking.chunks(of: trackIDs)
        guard !chunks.isEmpty else {
            return
        }
        try database.run(transaction: { _ in
            for chunk in chunks {
                try database.delete(
                    fromTable: TrackRow.tableName,
                    where: TrackRow.Properties.trackID.in(chunk),
                )
            }
        })
        logger.info("IndexStore", "deleteTracks(trackIDs:) count=\(trackIDs.count)")
    }
}
