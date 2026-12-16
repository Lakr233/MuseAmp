//
//  CatalogEviction.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

// DATA 10.4, in the order a pass applies them:
// 1. Not-found rows go `notFoundRetention` after the answer.
// 2. Servers beyond `maximumServers` (least recently used first) and
//    servers unused for `serverRetention` go in full. The most recently
//    used server always stays.
// 3. Rows not read for `unusedRetention` go, unless protected.
// 4. Above a row cap or the file cap, the least recently read rows that
//    are not protected go until every table is below `trimFraction` of
//    its cap.
// Protected: album and song IDs in the local library or in playlists, and
// the songs listed by those albums. They never go for age or size. When
// the protected IDs cannot be read, steps 3 and 4 are skipped.

public extension CatalogMetadataCache {
    /// Runs one eviction pass. Writes schedule it by themselves when they
    /// cross a cap; call it directly in tests or maintenance.
    func evictIfNeeded() async {
        let protected = await protectedIDsProvider()
        evict(protected: protected)
    }

    /// Deletes everything stored for one server and account (sign-out).
    /// Answers to requests that started before this call are dropped from
    /// then on, for the rest of the process.
    func removeAll(server: CatalogServerKey) {
        removedAt[server.rawValue] = clock()
        withDatabase("removeAll(server:)", fallback: ()) { db in
            try db.run(transaction: { [self] _ in
                try deleteServer(server.rawValue, db: db)
            })
            counts = try CatalogRowCounts.read(from: db)
            try db.incrementalVacuum(pages: 0)
        }
    }

    /// Deletes the whole file. The next call starts an empty cache.
    func removeAll() {
        resetFiles(reason: "removeAll")
    }

    /// Row counts as the cache keeps them (for tests and diagnostics).
    func storedRowCounts() -> (albums: Int, songs: Int, artists: Int, servers: Int) {
        withDatabase("storedRowCounts", fallback: (0, 0, 0, 0)) { db in
            counts = try CatalogRowCounts.read(from: db)
            return (counts.albums, counts.songs, counts.artists, counts.servers)
        }
    }
}

extension CatalogMetadataCache {
    func evict(protected: CatalogProtectedIDs?) {
        withDatabase("evict", fallback: ()) { db in
            let before = counts
            let fileIsOver = fileSize() > limits.maximumFileBytes
            var deleted = 0
            try db.run(transaction: { [self] _ in
                deleted += try expireNotFound(db)
                deleted += try trimServers(db)
                if let protected {
                    let shield = try expandedProtection(protected, db: db)
                    deleted += try removeUnused(db, shield: shield)
                    counts = try CatalogRowCounts.read(from: db)
                    deleted += try trimToCaps(db, shield: shield, fileIsOver: fileIsOver)
                } else {
                    logger.warning("CatalogMetadataCache", "evict skipped age and size limits: protected IDs unavailable")
                }
            })
            counts = try CatalogRowCounts.read(from: db)
            if deleted > 0 {
                try db.incrementalVacuum(pages: 0)
            }
            logger.info(
                "CatalogMetadataCache",
                "evict deleted=\(deleted) albums=\(before.albums)->\(counts.albums) songs=\(before.songs)->\(counts.songs) artists=\(before.artists)->\(counts.artists) servers=\(before.servers)->\(counts.servers)",
            )
        }
        lastEvictionAt = clock()
    }

    private func expireNotFound(_ db: WCDBSwift.Database) throws -> Int {
        let threshold = clock().timeIntervalSince1970 - limits.notFoundRetention
        var deleted = 0
        deleted += try deleteRows(CatalogAlbumRow.self, db: db) { row in
            row.state == CatalogEntityState.notFound.rawValue && row.fetchedAt < threshold
        }
        deleted += try deleteRows(CatalogSongRow.self, db: db) { row in
            row.state == CatalogEntityState.notFound.rawValue && row.fetchedAt < threshold
        }
        deleted += try deleteRows(CatalogArtistRow.self, db: db) { row in
            row.state == CatalogEntityState.notFound.rawValue && row.fetchedAt < threshold
        }
        return deleted
    }

    private func trimServers(_ db: WCDBSwift.Database) throws -> Int {
        let servers: [CatalogServerRow] = try db.getObjects(
            fromTable: CatalogServerRow.tableName,
            orderBy: [CatalogServerRow.Properties.lastUsedAt.order(.descending)],
        )
        let threshold = clock().timeIntervalSince1970 - limits.serverRetention
        var deleted = 0
        for (index, server) in servers.enumerated() where index > 0 {
            guard index >= limits.maximumServers || server.lastUsedAt < threshold else {
                continue
            }
            logger.info("CatalogMetadataCache", "evict removes a server rank=\(index)")
            deleted += try deleteServer(server.serverKey, db: db)
        }
        return deleted
    }

    /// The protected IDs plus every song listed by a protected album.
    private func expandedProtection(_ protected: CatalogProtectedIDs, db: WCDBSwift.Database) throws -> CatalogProtectedIDs {
        var shield = protected
        for chunk in QueryChunking.chunks(of: protected.albumIDs) {
            let values = try db.getColumn(
                on: CatalogAlbumTrackRow.Properties.songID,
                fromTable: CatalogAlbumTrackRow.tableName,
                where: CatalogAlbumTrackRow.Properties.albumID.in(chunk),
            )
            for value in values {
                shield.songIDs.insert(value.stringValue)
            }
        }
        return shield
    }

    private func removeUnused(_ db: WCDBSwift.Database, shield: CatalogProtectedIDs) throws -> Int {
        let threshold = clock().timeIntervalSince1970 - limits.unusedRetention
        var deleted = 0
        deleted += try deleteRows(CatalogAlbumRow.self, db: db) { row in
            row.accessedAt < threshold && !shield.albumIDs.contains(row.albumID)
        }
        deleted += try deleteRows(CatalogSongRow.self, db: db) { row in
            row.accessedAt < threshold && !shield.songIDs.contains(row.songID)
        }
        deleted += try deleteRows(CatalogArtistRow.self, db: db) { row in
            row.accessedAt < threshold
        }
        return deleted
    }

    private func trimToCaps(_ db: WCDBSwift.Database, shield: CatalogProtectedIDs, fileIsOver: Bool) throws -> Int {
        func target(count: Int, cap: Int) -> Int? {
            if count > cap {
                return Int(Double(cap) * limits.trimFraction)
            }
            if fileIsOver, count > 0 {
                return Int(Double(min(count, cap)) * limits.trimFraction)
            }
            return nil
        }
        var deleted = 0
        if let target = target(count: counts.albums, cap: limits.maximumAlbums) {
            deleted += try trim(CatalogAlbumRow.self, to: target, db: db) { shield.albumIDs.contains($0.albumID) }
        }
        if let target = target(count: counts.songs, cap: limits.maximumSongs) {
            deleted += try trim(CatalogSongRow.self, to: target, db: db) { shield.songIDs.contains($0.songID) }
        }
        if let target = target(count: counts.artists, cap: limits.maximumArtists) {
            deleted += try trim(CatalogArtistRow.self, to: target, db: db) { _ in false }
        }
        return deleted
    }

    /// Deletes the least recently read unprotected rows until `target` remain
    /// (or only protected rows are left).
    private func trim<Row: CatalogServerScopedRow & CatalogEvictableRow>(
        _: Row.Type,
        to target: Int,
        db: WCDBSwift.Database,
        isProtected: (Row.Key) -> Bool,
    ) throws -> Int {
        let keys = try Row.evictionKeys(db: db)
        var excess = keys.count - target
        guard excess > 0 else {
            return 0
        }
        var victims: [Row.Key] = []
        for key in keys.sorted(by: { $0.accessedAt < $1.accessedAt }) where excess > 0 && !isProtected(key) {
            victims.append(key)
            excess -= 1
        }
        try delete(Row.self, keys: victims, db: db)
        return victims.count
    }

    private func deleteRows<Row: CatalogServerScopedRow & CatalogEvictableRow>(
        _: Row.Type,
        db: WCDBSwift.Database,
        where shouldDelete: (Row.Key) -> Bool,
    ) throws -> Int {
        let victims = try Row.evictionKeys(db: db).filter(shouldDelete)
        try delete(Row.self, keys: victims, db: db)
        return victims.count
    }

    private func delete<Row: CatalogServerScopedRow & CatalogEvictableRow>(
        _: Row.Type,
        keys: [Row.Key],
        db: WCDBSwift.Database,
    ) throws {
        let byServer = Dictionary(grouping: keys, by: \.serverKey)
        for (server, keys) in byServer {
            for chunk in QueryChunking.chunks(of: keys.map(\.id)) {
                try Row.delete(ids: chunk, server: server, db: db)
            }
        }
    }

    @discardableResult
    func deleteServer(_ server: String, db: WCDBSwift.Database) throws -> Int {
        serverNotedAt[server] = nil
        let removed = try CatalogAlbumRow.evictionKeys(db: db).count(where: { $0.serverKey == server })
            + CatalogSongRow.evictionKeys(db: db).count(where: { $0.serverKey == server })
            + CatalogArtistRow.evictionKeys(db: db).count(where: { $0.serverKey == server })
        try db.delete(fromTable: CatalogAlbumRow.tableName, where: CatalogAlbumRow.Properties.serverKey == server)
        try db.delete(fromTable: CatalogAlbumTrackRow.tableName, where: CatalogAlbumTrackRow.Properties.serverKey == server)
        try db.delete(fromTable: CatalogAlbumArtistKeyRow.tableName, where: CatalogAlbumArtistKeyRow.Properties.serverKey == server)
        try db.delete(fromTable: CatalogSongRow.tableName, where: CatalogSongRow.Properties.serverKey == server)
        try db.delete(fromTable: CatalogArtistRow.tableName, where: CatalogArtistRow.Properties.serverKey == server)
        try db.delete(fromTable: CatalogArtistAlbumRow.tableName, where: CatalogArtistAlbumRow.Properties.serverKey == server)
        try db.delete(fromTable: CatalogServerRow.tableName, where: CatalogServerRow.Properties.serverKey == server)
        return removed
    }

    // MARK: - Search text

    /// Folds rows that have no search text, or every row when the stored
    /// text came from another folding version.
    func refoldSearchText() {
        guard let folding else {
            return
        }
        withDatabase("refoldSearchText", fallback: ()) { db in
            let stamped = try db.metaInt(in: Self.metaTableName, for: "search_text_version")
            let everything = stamped != folding.version
            try db.run(transaction: { [self] _ in
                try refold(CatalogAlbumRow.self, everything: everything, db: db) { row in
                    row.searchText = searchText(row.record.searchFields)
                }
                try refold(CatalogSongRow.self, everything: everything, db: db) { row in
                    row.searchText = searchText(row.record.searchFields)
                }
                try refold(CatalogArtistRow.self, everything: everything, db: db) { row in
                    row.searchText = searchText(row.record.searchFields)
                }
                try db.setMetaValue(String(folding.version), in: Self.metaTableName, for: "search_text_version")
            })
        }
    }
}

extension CatalogMetadataCache {
    private func refold<Row: CatalogServerScopedRow & TableCodable & CatalogSearchableRow>(
        _: Row.Type,
        everything: Bool,
        db: WCDBSwift.Database,
        update: (inout Row) -> Void,
    ) throws {
        let rows: [Row] = try db.getObjects(
            fromTable: Row.tableName,
            // Not `everything ? nil : …`: WCDB reads an optional expression
            // as a NULL literal, and `WHERE NULL` matches nothing.
            where: everything ? Row.serverKeyProperty.isNotNull() : Row.searchTextProperty.isNull(),
        )
        guard !rows.isEmpty else {
            return
        }
        try db.insertOrReplace(rows.map { row in
            var row = row
            update(&row)
            return row
        }, intoTable: Row.tableName)
    }
}

protocol CatalogSearchableRow {
    static var searchTextProperty: Property { get }
}

extension CatalogAlbumRow: CatalogSearchableRow {
    static var searchTextProperty: Property {
        Properties.searchText.asProperty()
    }
}

extension CatalogSongRow: CatalogSearchableRow {
    static var searchTextProperty: Property {
        Properties.searchText.asProperty()
    }
}

extension CatalogArtistRow: CatalogSearchableRow {
    static var searchTextProperty: Property {
        Properties.searchText.asProperty()
    }
}

/// The columns eviction reads for every row: who owns it and when it was
/// last read.
struct CatalogEvictionKey: Hashable {
    let serverKey: String
    let id: String
    let accessedAt: Double
    let state: Int
    /// 0 when never fetched.
    let fetchedAt: Double

    var albumID: String {
        id
    }

    var songID: String {
        id
    }
}

protocol CatalogEvictableRow {
    typealias Key = CatalogEvictionKey
    static func evictionKeys(db: WCDBSwift.Database) throws -> [CatalogEvictionKey]
    /// Deletes these rows and what hangs off them (track and album lists).
    static func delete(ids: [String], server: String, db: WCDBSwift.Database) throws
}

extension CatalogServerScopedRow {
    static func readEvictionKeys(db: WCDBSwift.Database) throws -> [CatalogEvictionKey] {
        let rows = try db.getRows(
            on: [serverKeyProperty, idProperty, accessedAtProperty, stateProperty, fetchedAtProperty],
            fromTable: tableName,
        )
        return rows.compactMap { row in
            guard row.count == 5 else {
                return nil
            }
            return CatalogEvictionKey(
                serverKey: row[0].stringValue,
                id: row[1].stringValue,
                accessedAt: row[2].doubleValue,
                state: Int(row[3].int64Value),
                fetchedAt: row[4].doubleValue,
            )
        }
    }
}

extension CatalogAlbumRow: CatalogEvictableRow {
    static func evictionKeys(db: WCDBSwift.Database) throws -> [CatalogEvictionKey] {
        try readEvictionKeys(db: db)
    }

    static func delete(ids: [String], server: String, db: WCDBSwift.Database) throws {
        try db.delete(fromTable: tableName, where: Properties.serverKey == server && Properties.albumID.in(ids))
        try db.delete(
            fromTable: CatalogAlbumTrackRow.tableName,
            where: CatalogAlbumTrackRow.Properties.serverKey == server && CatalogAlbumTrackRow.Properties.albumID.in(ids),
        )
        try db.delete(
            fromTable: CatalogAlbumArtistKeyRow.tableName,
            where: CatalogAlbumArtistKeyRow.Properties.serverKey == server && CatalogAlbumArtistKeyRow.Properties.albumID.in(ids),
        )
    }
}

extension CatalogSongRow: CatalogEvictableRow {
    static func evictionKeys(db: WCDBSwift.Database) throws -> [CatalogEvictionKey] {
        try readEvictionKeys(db: db)
    }

    static func delete(ids: [String], server: String, db: WCDBSwift.Database) throws {
        try db.delete(fromTable: tableName, where: Properties.serverKey == server && Properties.songID.in(ids))
    }
}

extension CatalogArtistRow: CatalogEvictableRow {
    static func evictionKeys(db: WCDBSwift.Database) throws -> [CatalogEvictionKey] {
        try readEvictionKeys(db: db)
    }

    static func delete(ids: [String], server: String, db: WCDBSwift.Database) throws {
        try db.delete(fromTable: tableName, where: Properties.serverKey == server && Properties.artistID.in(ids))
        try db.delete(
            fromTable: CatalogArtistAlbumRow.tableName,
            where: CatalogArtistAlbumRow.Properties.serverKey == server && CatalogArtistAlbumRow.Properties.artistID.in(ids),
        )
    }
}
