//
//  IndexStore.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
@preconcurrency import WCDBSwift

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
            guard let first = tracks.first else {
                return nil
            }
            // Prefer a track whose artwork cache actually exists on disk: after
            // merging new songs into an album, a freshly imported cover must win
            // over tracks that claim embedded artwork but have no usable file.
            let artworkTrackID = tracks.first(where: { artworkFileExists($0.trackID) })?.trackID
                ?? tracks.first(where: \.hasEmbeddedArtwork)?.trackID
            return AlbumGroup(
                albumID: first.albumID,
                albumTitle: first.albumTitle,
                artistName: AlbumArtistResolver.albumArtistName(for: tracks) ?? first.artistName,
                albumArtistName: AlbumArtistResolver.taggedAlbumArtistName(for: tracks),
                trackCount: tracks.count,
                artworkTrackID: artworkTrackID,
                totalDurationSeconds: tracks.reduce(0) { $0 + $1.durationSeconds },
                latestModifiedAt: tracks.map(\.updatedAt).max(),
            )
        }
        .sorted {
            if $0.artistName == $1.artistName {
                return $0.albumTitle < $1.albumTitle
            }
            return $0.artistName < $1.artistName
        }
    }

    func librarySummary() throws -> LibrarySummary {
        let tracks = try allTracks()
        return LibrarySummary(
            trackCount: tracks.count,
            albumCount: Set(tracks.map(\.albumID)).count,
            totalSizeBytes: tracks.reduce(0) { $0 + $1.fileSizeBytes },
            totalDurationSeconds: tracks.reduce(0) { $0 + $1.durationSeconds },
        )
    }

    func trackSnapshotByRelativePath() throws -> [String: AudioTrackRecord] {
        try Dictionary(uniqueKeysWithValues: allTracks().map { ($0.relativePath, $0) })
    }

    func trackIDs() throws -> Set<String> {
        try Set(allTracks().map(\.trackID))
    }

    func allTrackRelativePaths() throws -> [String: String] {
        try Dictionary(uniqueKeysWithValues: allTracks().map { ($0.trackID, $0.relativePath) })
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
}
