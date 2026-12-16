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
    static let metaTableName = "index_meta"

    let database: WCDBSwift.Database
    private let logger: DatabaseLogger
    let knownKeysCache = KnownCreditKeysCache()
    let artworkFileExists: @Sendable (String) -> Bool
    /// False while the version 2 tables cannot be created or migrated for
    /// a reason other than damage. Writes then touch only the columns every
    /// build knows, reads use the slower path, and the background pass tries
    /// again. Shared by every copy of the store.
    private let browseFlag = BrowseEnabledFlag()
    var browseEnabled: Bool {
        browseFlag.value
    }

    /// Opens the file and creates the tables of every version. Throws only
    /// when the tables older builds know cannot be created.
    init(databaseURL: URL, logger: DatabaseLogger, artworkFileExists: @escaping @Sendable (String) -> Bool = { _ in false }) throws {
        database = WCDBSwift.Database(at: databaseURL.path)
        self.logger = logger
        self.artworkFileExists = artworkFileExists
        try database.createTable(TrackRow.tableName, of: TrackRow.self)
        try database.createTable(Self.metaTableName, of: MetaRow.self)
        do {
            try Self.createBrowseTables(in: database)
            browseFlag.value = true
        } catch {
            if Self.isDamage(error) || database.isAlreadyCorrupted() {
                throw error
            }
            logger.error("IndexStore", "browse tables unavailable, keeping the version 1 path error=\(error.localizedDescription)")
        }
    }

    static func createBrowseTables(in database: WCDBSwift.Database) throws {
        try database.createTable(TrackKeysRow.tableName, of: TrackKeysRow.self)
        try database.createTable(TrackCreatedIndexRow.tableName, of: TrackCreatedIndexRow.self)
        try database.createTable(TrackSourceCreditsRow.tableName, of: TrackSourceCreditsRow.self)
        try database.createTable(RecoveredTrackRow.tableName, of: RecoveredTrackRow.self)
        try database.createTable(AlbumRow.tableName, of: AlbumRow.self)
        try database.createTable(AlbumArtistRow.tableName, of: AlbumArtistRow.self)
        try database.createTable(TrackArtistRow.tableName, of: TrackArtistRow.self)
        try database.createTable(ArtistRow.tableName, of: ArtistRow.self)
    }

    /// The file itself is damaged: the only errors that justify setting it
    /// aside and rebuilding from the audio files.
    static func isDamage(_ error: any Error) -> Bool {
        guard let error = error as? WCDBError else {
            return false
        }
        return error.code == .Corrupt || error.code == .NotADatabase
    }

    func disableBrowse() {
        browseFlag.value = false
    }

    /// Tries the version 2 setup that bootstrap deferred once more.
    func retryBrowseSetup() throws {
        try Self.createBrowseTables(in: database)
        _ = try migrateBrowse()
        browseFlag.value = true
    }

    var maintainer: BrowseIndexMaintainer {
        BrowseIndexMaintainer(database: database, knownKeysCache: knownKeysCache, artworkFileExists: artworkFileExists)
    }

    /// Runs the schema steps. Step 2 adds the browse index: it only marks
    /// the derived data for the background pass, as a full reset when an
    /// older build wrote to the file since.
    func migrate() throws -> SchemaMigrationReport {
        let migrator = SchemaMigrator(metaTable: Self.metaTableName, steps: Self.migrationSteps)
        return try migrator.migrate(database)
    }

    /// Runs the schema steps and stamps the current format.
    func migrateBrowse() throws -> SchemaMigrationReport {
        let migration = try migrate()
        if try formatVersion() != DatabaseFormat.indexFormatVersion {
            try setMeta(String(DatabaseFormat.indexFormatVersion), for: "format_version")
        }
        return migration
    }

    static let migrationSteps: [SchemaMigrationStep] = [
        SchemaMigrationStep(version: 2, name: "browse-index") { database, report in
            let state: BrowseIndexMeta.State = report.regressed ? .pendingFull : .pending
            try database.setMetaValue(state.rawValue, in: metaTableName, for: BrowseIndexMeta.stateKey)
        },
    ]

    func schemaVersion() throws -> Int? {
        try database.metaInt(in: Self.metaTableName, for: "schema_version")
    }

    func formatVersion() throws -> Int? {
        try database.metaInt(in: Self.metaTableName, for: "format_version")
    }

    func setSchemaVersions(schema: Int, format: Int) throws {
        try database.setMetaValue(String(schema), in: Self.metaTableName, for: "schema_version")
        try database.setMetaValue(String(format), in: Self.metaTableName, for: "format_version")
        let maxSeen = try database.metaInt(in: Self.metaTableName, for: SchemaMigrator.maxSchemaSeenKey) ?? 0
        if schema > maxSeen {
            try database.setMetaValue(String(schema), in: Self.metaTableName, for: SchemaMigrator.maxSchemaSeenKey)
        }
    }

    func metaString(_ key: String) throws -> String? {
        try database.metaString(in: Self.metaTableName, for: key)
    }

    func setMeta(_ value: String, for key: String) throws {
        try database.setMetaValue(value, in: Self.metaTableName, for: key)
    }

    func removeMeta(_ key: String) throws {
        try database.delete(fromTable: Self.metaTableName, where: MetaRow.Properties.key == key)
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

    /// Dates added salvaged from a damaged index, by track ID.
    func recoveredCreatedAt() throws -> [String: Date] {
        guard browseEnabled else {
            return [:]
        }
        let rows: [RecoveredTrackRow] = try database.getObjects(fromTable: RecoveredTrackRow.tableName)
        return Dictionary(rows.map { ($0.trackID, $0.createdAt) }, uniquingKeysWith: { first, _ in first })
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

    /// Writes and deletes track rows in one transaction, with their derived
    /// rows. `sources` holds the source artist lists to store (nil lists keep
    /// what is stored).
    @discardableResult
    func applyTrackWrites(
        upserts: [AudioTrackRecord],
        sources: [String: TrackSourceCreditsUpdate] = [:],
        deletes: [String] = [],
    ) throws -> BrowseTouch {
        guard !upserts.isEmpty || !deletes.isEmpty else {
            return BrowseTouch()
        }
        var touch = BrowseTouch()
        try database.run(transaction: { _ in
            if browseEnabled {
                touch = try maintainer.applyTrackWrites(upserts: upserts, sources: sources, deletes: deletes)
                if touch.knownKeysChanged {
                    try setMeta("1", for: BrowseIndexMeta.creditsPendingKey)
                }
            } else {
                for record in upserts {
                    try database.insertOrReplace(TrackRow(from: record), intoTable: TrackRow.tableName)
                }
                for chunk in QueryChunking.chunks(of: deletes) {
                    try database.delete(fromTable: TrackRow.tableName, where: TrackRow.Properties.trackID.in(chunk))
                }
            }
        })
        logger.info("IndexStore", "applyTrackWrites upserts=\(upserts.count) deletes=\(deletes.count) albums=\(touch.albumIDs.count) artists=\(touch.artistKeys.count)")
        return touch
    }

    /// Runs `body` and then refreshes the derived rows of `trackIDs`, in one
    /// transaction.
    private func updateInPlace(trackIDs: some Collection<String>, _ body: () throws -> Void) throws -> BrowseTouch {
        var touch = BrowseTouch()
        let ids = Array(trackIDs)
        try withoutActuallyEscaping(body) { body in
            try database.run(transaction: { _ in
                try body()
                if browseEnabled {
                    touch = try maintainer.refreshTracks(trackIDs: ids)
                    if touch.knownKeysChanged {
                        try setMeta("1", for: BrowseIndexMeta.creditsPendingKey)
                    }
                }
            })
        }
        return touch
    }

    /// Writes each tag only into a column that is still empty, so a row
    /// deleted or re-indexed in the meantime is neither recreated nor
    /// overwritten.
    @discardableResult
    func fillMissingTags(_ tagsByTrackID: [String: TrackTags]) throws -> BrowseTouch {
        guard !tagsByTrackID.isEmpty else {
            return BrowseTouch()
        }

        let touch = try updateInPlace(trackIDs: tagsByTrackID.keys) {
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
        }
        logger.info("IndexStore", "fillMissingTags count=\(tagsByTrackID.count)")
        return touch
    }

    /// Replaces a track or disc number only while the row still holds the
    /// stale value it was read with, so a row changed in the meantime is left
    /// alone.
    @discardableResult
    func repairNumbers(_ repairs: [String: TrackNumberRepair]) throws -> BrowseTouch {
        guard !repairs.isEmpty else {
            return BrowseTouch()
        }

        let touch = try updateInPlace(trackIDs: repairs.keys) {
            for (trackID, repair) in repairs {
                if let change = repair.track {
                    try updateColumn(.trackNumber, to: change.position, where: TrackRow.Properties.trackID == trackID && TrackRow.Properties.trackNumber == change.stale)
                }
                if let change = repair.disc {
                    try updateColumn(.discNumber, to: change.position, where: TrackRow.Properties.trackID == trackID && TrackRow.Properties.discNumber == change.stale)
                }
            }
        }
        logger.info("IndexStore", "repairNumbers count=\(repairs.count)")
        return touch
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

    /// Deletes these rows and their derived rows in one transaction.
    @discardableResult
    func deleteTracks(trackIDs: some Collection<String>) throws -> BrowseTouch {
        try applyTrackWrites(upserts: [], deletes: Array(trackIDs))
    }
}
