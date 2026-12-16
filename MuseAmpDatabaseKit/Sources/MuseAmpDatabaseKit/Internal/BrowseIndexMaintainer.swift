//
//  BrowseIndexMaintainer.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

/// What a write changed in the browse index.
struct BrowseTouch: Equatable {
    var albumIDs: Set<String> = []
    var artistKeys: Set<String> = []
    /// The set of known whole credits grew or shrank, so ambiguous credits
    /// elsewhere may split differently now.
    var knownKeysChanged = false

    mutating func formUnion(_ other: BrowseTouch) {
        albumIDs.formUnion(other.albumIDs)
        artistKeys.formUnion(other.artistKeys)
        knownKeysChanged = knownKeysChanged || other.knownKeysChanged
    }
}

/// The source artist lists to store for a track. A nil list keeps what is
/// stored, so a source without lists never erases one.
struct TrackSourceCreditsUpdate: Equatable {
    var artistNames: [String]?
    var albumArtistNames: [String]?
}

/// The distinct whole credits of the library (`credit_key` and
/// `album_credit_key`), kept in memory between writes.
final class KnownCreditKeysCache: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: Set<String>?

    func current(load: () throws -> Set<String>) rethrows -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        if let keys {
            return keys
        }
        let loaded = try load()
        keys = loaded
        return loaded
    }

    func replace(with newKeys: Set<String>) {
        lock.lock()
        keys = newKeys
        lock.unlock()
    }

    func invalidate() {
        lock.lock()
        keys = nil
        lock.unlock()
    }
}

/// Keeps the derived tables (`albums`, `artists`, `track_artists`,
/// `album_artists` and the key columns of `tracks`) equal to what a full
/// build from `tracks` would give. Every method runs inside the caller's
/// transaction.
struct BrowseIndexMaintainer {
    let database: WCDBSwift.Database
    let knownKeysCache: KnownCreditKeysCache
    let artworkFileExists: (String) -> Bool
    var batchSize = 500

    // MARK: - Writes

    /// Writes track rows and their derived rows, deletes tracks, and
    /// recomputes every album and artist they touch.
    func applyTrackWrites(
        upserts: [AudioTrackRecord],
        sources: [String: TrackSourceCreditsUpdate],
        deletes: [String],
    ) throws -> BrowseTouch {
        let touchedIDs = Set(upserts.map(\.trackID)).union(deletes)
        guard !touchedIDs.isEmpty else {
            return BrowseTouch()
        }
        var touch = BrowseTouch()
        let before = try trackFacts(forTrackIDs: touchedIDs)
        touch.albumIDs.formUnion(before.albumIDs)
        touch.artistKeys.formUnion(before.artistKeys)

        for record in upserts {
            try database.insertOrReplace(TrackRow(from: record), intoTable: TrackRow.tableName)
        }
        try storeSources(sources)
        if !deletes.isEmpty {
            for chunk in QueryChunking.chunks(of: deletes) {
                try database.delete(fromTable: TrackRow.tableName, where: TrackRow.Properties.trackID.in(chunk))
                try database.delete(fromTable: TrackArtistRow.tableName, where: TrackArtistRow.Properties.trackID.in(chunk))
                try database.delete(fromTable: TrackSourceCreditsRow.tableName, where: TrackSourceCreditsRow.Properties.trackID.in(chunk))
            }
        }

        let rows = upserts.map { TrackRow(from: $0) }
        let written = try deriveAndWriteTracks(rows)
        touch.formUnion(written)
        touch.albumIDs.formUnion(upserts.map(\.albumID))
        if try forgetVanishedKeys(before.wholeKeys) {
            touch.knownKeysChanged = true
        }
        try finishTouch(&touch)
        return touch
    }

    /// Recomputes the derived values of tracks whose row changed in place
    /// (tag backfill, artwork flag).
    func refreshTracks(trackIDs: some Collection<String>) throws -> BrowseTouch {
        let ids = Set(trackIDs)
        guard !ids.isEmpty else {
            return BrowseTouch()
        }
        var touch = BrowseTouch()
        let before = try trackFacts(forTrackIDs: ids)
        touch.albumIDs.formUnion(before.albumIDs)
        touch.artistKeys.formUnion(before.artistKeys)
        let rows = try trackRows(forTrackIDs: ids)
        try touch.formUnion(deriveAndWriteTracks(rows))
        if try forgetVanishedKeys(before.wholeKeys) {
            touch.knownKeysChanged = true
        }
        try finishTouch(&touch)
        return touch
    }

    /// Re-stats the artwork cache of these tracks (every track when nil)
    /// and recomputes the albums and artists whose cover changes.
    func refreshArtworkFlags(trackIDs: Set<String>?) throws -> BrowseTouch {
        let columns: [any ResultColumnConvertible] = [
            TrackKeysRow.Properties.trackID,
            TrackKeysRow.Properties.artworkCached,
            TrackRow.Properties.albumID,
        ]
        var rows: MultiRowsValue = []
        if let trackIDs {
            for chunk in QueryChunking.chunks(of: trackIDs) {
                try rows += database.getRows(on: columns, fromTable: TrackRow.tableName, where: TrackRow.Properties.trackID.in(chunk))
            }
        } else {
            rows = try database.getRows(on: columns, fromTable: TrackRow.tableName)
        }
        var touch = BrowseTouch()
        for row in rows where row.count == 3 {
            let trackID = row[0].stringValue
            let cached = artworkFileExists(trackID)
            guard cached != (row[1].int64Value != 0) else {
                continue
            }
            let value: [(any ColumnEncodable)?] = [cached]
            try database.update(
                table: TrackRow.tableName,
                on: [TrackKeysRow.Properties.artworkCached],
                with: value,
                where: TrackRow.Properties.trackID == trackID,
            )
            touch.albumIDs.insert(row[2].stringValue)
        }
        guard !touch.albumIDs.isEmpty else {
            return touch
        }
        return try recomputeReportingChanges(albumIDs: touch.albumIDs, artistKeys: [])
    }

    // MARK: - Background pass

    /// Computes keys and credits for up to `batchSize` rows whose
    /// `keys_version` is behind. Albums and artists are left to the caller,
    /// which recomputes them all once the batches are done. Returns how many
    /// rows it processed (0 when none are left).
    func backfillBatch() throws -> Int {
        let ids = try database.getColumn(
            on: TrackKeysRow.Properties.trackID,
            fromTable: TrackRow.tableName,
            where: TrackKeysRow.Properties.keysVersion < DatabaseFormat.browseIndexVersion,
            limit: batchSize,
        ).map(\.stringValue)
        guard !ids.isEmpty else {
            return 0
        }
        let rows = try trackRows(forTrackIDs: ids)
        _ = try deriveAndWriteTracks(rows)
        // A row that did not load must not stall the pass: stamp it, the
        // next write to it derives its keys.
        let skipped = Set(ids).subtracting(rows.map(\.trackID))
        if !skipped.isEmpty {
            let current: [(any ColumnEncodable)?] = [DatabaseFormat.browseIndexVersion]
            try database.update(
                table: TrackRow.tableName,
                on: [TrackKeysRow.Properties.keysVersion],
                with: current,
                where: TrackRow.Properties.trackID.in(Array(skipped)),
            )
        }
        return ids.count
    }

    /// Marks every row for the backfill (new key algorithm or OS version).
    func markAllStale() throws {
        let stale: [(any ColumnEncodable)?] = [0]
        try database.update(
            table: TrackRow.tableName,
            on: [TrackKeysRow.Properties.keysVersion],
            with: stale,
        )
        knownKeysCache.invalidate()
    }

    func pendingTrackCount() throws -> Int {
        try database.getValue(
            on: TrackKeysRow.Properties.trackID.count(),
            fromTable: TrackRow.tableName,
            where: TrackKeysRow.Properties.keysVersion < DatabaseFormat.browseIndexVersion,
        ).intValue
    }

    /// Empties the derived tables and marks every track for the backfill.
    func resetAll() throws {
        try database.delete(fromTable: AlbumRow.tableName)
        try database.delete(fromTable: AlbumArtistRow.tableName)
        try database.delete(fromTable: TrackArtistRow.tableName)
        try database.delete(fromTable: ArtistRow.tableName)
        try markAllStale()
    }

    /// Deletes derived rows that point at nothing: credits of deleted
    /// tracks, albums without tracks, artists nobody names, source credits
    /// of tracks that are gone; and adds missing album rows. An older build
    /// deletes tracks without touching these tables.
    @discardableResult
    func repairOrphans() throws -> BrowseTouch {
        var touch = BrowseTouch()
        let trackIDs = try Set(database.getColumn(on: TrackRow.Properties.trackID, fromTable: TrackRow.tableName).map(\.stringValue))
        let creditTrackIDs = try Set(database.getColumn(on: TrackArtistRow.Properties.trackID, fromTable: TrackArtistRow.tableName).map(\.stringValue))
        let orphanCredits = creditTrackIDs.subtracting(trackIDs)
        if !orphanCredits.isEmpty {
            let affected = try database.getColumn(
                on: TrackArtistRow.Properties.artistKey,
                fromTable: TrackArtistRow.tableName,
                where: TrackArtistRow.Properties.trackID.in(Array(orphanCredits)),
            ).map(\.stringValue)
            touch.artistKeys.formUnion(affected)
            for chunk in QueryChunking.chunks(of: orphanCredits) {
                try database.delete(fromTable: TrackArtistRow.tableName, where: TrackArtistRow.Properties.trackID.in(chunk))
            }
        }
        let sourceTrackIDs = try Set(database.getColumn(on: TrackSourceCreditsRow.Properties.trackID, fromTable: TrackSourceCreditsRow.tableName).map(\.stringValue))
        for chunk in QueryChunking.chunks(of: sourceTrackIDs.subtracting(trackIDs)) {
            try database.delete(fromTable: TrackSourceCreditsRow.tableName, where: TrackSourceCreditsRow.Properties.trackID.in(chunk))
        }

        let trackAlbumIDs = try Set(database.getDistinctColumn(on: TrackRow.Properties.albumID, fromTable: TrackRow.tableName).map(\.stringValue))
        let albumIDs = try Set(database.getColumn(on: AlbumRow.Properties.albumID, fromTable: AlbumRow.tableName).map(\.stringValue))
        let ownerAlbumIDs = try Set(database.getDistinctColumn(on: AlbumArtistRow.Properties.albumID, fromTable: AlbumArtistRow.tableName).map(\.stringValue))
        touch.albumIDs.formUnion(albumIDs.subtracting(trackAlbumIDs))
        touch.albumIDs.formUnion(ownerAlbumIDs.subtracting(trackAlbumIDs))
        touch.albumIDs.formUnion(trackAlbumIDs.subtracting(albumIDs))

        let artistKeys = try Set(database.getColumn(on: ArtistRow.Properties.artistKey, fromTable: ArtistRow.tableName).map(\.stringValue))
        let creditedKeys = try Set(database.getDistinctColumn(on: TrackArtistRow.Properties.artistKey, fromTable: TrackArtistRow.tableName).map(\.stringValue))
        let ownerKeys = try Set(database.getDistinctColumn(on: AlbumArtistRow.Properties.artistKey, fromTable: AlbumArtistRow.tableName).map(\.stringValue))
        let namedKeys = creditedKeys.union(ownerKeys)
        touch.artistKeys.formUnion(artistKeys.subtracting(namedKeys))
        touch.artistKeys.formUnion(namedKeys.subtracting(artistKeys))
        try finishTouch(&touch)
        return touch
    }

    /// Parses again every track whose credit has an unclear separator,
    /// with the current known set, and rewrites those whose result changed.
    /// Albums and artists are left to the caller.
    @discardableResult
    func reevaluateAmbiguousCredits() throws -> BrowseTouch {
        let ids = try database.getColumn(
            on: TrackKeysRow.Properties.trackID,
            fromTable: TrackRow.tableName,
            where: TrackKeysRow.Properties.creditFlags != 0,
        ).map(\.stringValue)
        guard !ids.isEmpty else {
            return BrowseTouch()
        }
        var touch = BrowseTouch()
        let knownKeys = try loadKnownKeys()
        knownKeysCache.replace(with: knownKeys)
        var context = BrowseDerivationContext(knownKeys: knownKeys)
        let rows = try trackRows(forTrackIDs: ids)
        let sources = try sourceRows(forTrackIDs: ids)
        let storedCredits = try creditRows(forTrackIDs: ids)
        var albumIDs = Set<String>()
        for row in rows {
            albumIDs.insert(row.albumID)
            let values = BrowseDerivation.trackValues(
                row,
                source: sources[row.trackID],
                artworkCached: false,
                context: &context,
            )
            let stored = storedCredits[row.trackID] ?? []
            guard Set(stored) != Set(values.credits) else {
                continue
            }
            touch.artistKeys.formUnion(stored.map(\.artistKey))
            touch.artistKeys.formUnion(values.credits.map(\.artistKey))
            try database.delete(fromTable: TrackArtistRow.tableName, where: TrackArtistRow.Properties.trackID == row.trackID)
            try database.insert(values.credits, intoTable: TrackArtistRow.tableName)
        }
        // Album owners come from an album credit that may be ambiguous too.
        touch.albumIDs.formUnion(albumIDs)
        return touch
    }

    /// True when the derived tables need the background pass: rows behind,
    /// albums missing or orphaned credits.
    func needsRepair() throws -> Bool {
        if try pendingTrackCount() > 0 {
            return true
        }
        let trackAlbumCount = try database.getValue(
            on: TrackRow.Properties.albumID.count(isDistinct: true),
            fromTable: TrackRow.tableName,
        ).intValue
        let albumCount = try database.getValue(on: AlbumRow.Properties.albumID.count(), fromTable: AlbumRow.tableName).intValue
        if trackAlbumCount != albumCount {
            return true
        }
        let creditTrackCount = try database.getValue(
            on: TrackArtistRow.Properties.trackID.count(isDistinct: true),
            fromTable: TrackArtistRow.tableName,
        ).intValue
        let trackCount = try database.getValue(on: TrackRow.Properties.trackID.count(), fromTable: TrackRow.tableName).intValue
        return creditTrackCount != trackCount
    }

    // MARK: - Derivation

    private func deriveAndWriteTracks(_ rows: [TrackRow]) throws -> BrowseTouch {
        guard !rows.isEmpty else {
            return BrowseTouch()
        }
        var touch = BrowseTouch()
        let stored = try knownKeysCache.current(load: loadKnownKeys)
        var scratch = BrowseDerivationContext(knownKeys: [])
        var newKeys = Set<String>()
        for row in rows {
            newKeys.formUnion(BrowseDerivation.knownKeys(artistName: row.artistName, albumArtistName: row.albumArtistName, context: &scratch))
        }
        let knownKeys = stored.union(newKeys)
        if knownKeys.count != stored.count {
            knownKeysCache.replace(with: knownKeys)
            touch.knownKeysChanged = true
        }

        var context = BrowseDerivationContext(knownKeys: knownKeys)
        let sources = try sourceRows(forTrackIDs: rows.map(\.trackID))
        var credits: [TrackArtistRow] = []
        for row in rows {
            let values = BrowseDerivation.trackValues(
                row,
                source: sources[row.trackID],
                artworkCached: artworkFileExists(row.trackID),
                context: &context,
            )
            try database.update(
                table: TrackRow.tableName,
                on: Self.keyColumns,
                with: values.keys,
                where: TrackRow.Properties.trackID == row.trackID,
            )
            credits.append(contentsOf: values.credits)
            touch.albumIDs.insert(row.albumID)
            touch.artistKeys.formUnion(values.credits.map(\.artistKey))
        }
        for chunk in QueryChunking.chunks(of: rows.map(\.trackID)) {
            try database.delete(fromTable: TrackArtistRow.tableName, where: TrackArtistRow.Properties.trackID.in(chunk))
        }
        if !credits.isEmpty {
            try database.insert(credits, intoTable: TrackArtistRow.tableName)
        }
        return touch
    }

    private static let keyColumns: [TrackKeysRow.Properties] = [
        .titleSortKey, .titleSection, .artistSortKey, .artistSection, .albumSortKey, .albumSection,
        .creditKey, .albumCreditKey, .creditFlags, .year, .artworkCached, .keysVersion,
    ]

    /// Recomputes the touched albums, then every artist they or the writes
    /// touched.
    func finishTouch(_ touch: inout BrowseTouch) throws {
        if !touch.albumIDs.isEmpty {
            try touch.artistKeys.formUnion(recomputeAlbums(touch.albumIDs).ownerKeys)
        }
        if !touch.artistKeys.isEmpty {
            try recomputeArtists(touch.artistKeys)
        }
    }

    /// Recomputes these albums and the artists they and `artistKeys` name,
    /// and returns only what actually changed.
    func recomputeReportingChanges(albumIDs: Set<String>, artistKeys: Set<String>) throws -> BrowseTouch {
        let albums = try recomputeAlbums(albumIDs)
        let changedArtists = try recomputeArtists(artistKeys.union(albums.ownerKeys))
        return BrowseTouch(albumIDs: albums.changed, artistKeys: changedArtists)
    }

    /// Writes or deletes the album rows and owners of these albums (every
    /// album when nil). Returns the albums whose row or owners changed, and
    /// the owner keys before and after, whose artist rows may change.
    @discardableResult
    func recomputeAlbums(_ albumIDs: Set<String>?) throws -> (changed: Set<String>, ownerKeys: Set<String>) {
        var ownerKeys = Set<String>()
        var changed = Set<String>()
        let chunks: [[String]] = if let albumIDs {
            QueryChunking.chunks(of: albumIDs)
        } else {
            [[]]
        }
        for chunk in chunks {
            // `.map`, not `cond ? nil : expr`: WCDB's Expression takes a nil
            // literal as SQL NULL, and `WHERE NULL` matches no row.
            let trackCondition = albumIDs.map { _ in TrackRow.Properties.albumID.in(chunk) }
            let ownerCondition = albumIDs.map { _ in AlbumArtistRow.Properties.albumID.in(chunk) }
            let trackRows: [TrackRow] = try database.getObjects(fromTable: TrackRow.tableName, where: trackCondition)
            let keyRows: [TrackKeysRow] = try database.getObjects(
                on: TrackKeysRow.Properties.all,
                fromTable: TrackRow.tableName,
                where: trackCondition,
            )
            let keysByID = Dictionary(keyRows.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
            let sources = try sourceRows(forTrackIDs: trackRows.map(\.trackID), all: albumIDs == nil)
            let oldOwners: [AlbumArtistRow] = try database.getObjects(fromTable: AlbumArtistRow.tableName, where: ownerCondition)
            ownerKeys.formUnion(oldOwners.map(\.artistKey))
            let albumCondition = albumIDs.map { _ in AlbumRow.Properties.albumID.in(chunk) }
            let oldAlbums: [AlbumRow] = try database.getObjects(fromTable: AlbumRow.tableName, where: albumCondition)
            var oldByID: [String: (album: AlbumRow?, owners: Set<AlbumArtistRow>)] = [:]
            for album in oldAlbums {
                oldByID[album.albumID] = (album, [])
            }
            for owner in oldOwners {
                oldByID[owner.albumID, default: (nil, [])].owners.insert(owner)
            }

            var grouped: [String: [BrowseDerivation.AlbumTrack]] = [:]
            for row in trackRows {
                grouped[row.albumID, default: []].append(BrowseDerivation.AlbumTrack(
                    record: row.toModel(),
                    keys: keysByID[row.trackID],
                    source: sources[row.trackID],
                ))
            }
            let knownKeys = try knownKeysCache.current(load: loadKnownKeys)
            var context = BrowseDerivationContext(knownKeys: knownKeys)
            var albums: [AlbumRow] = []
            var owners: [AlbumArtistRow] = []
            var chunkChanged = Set<String>()
            for (albumID, tracks) in grouped {
                guard let values = BrowseDerivation.albumValues(albumID: albumID, tracks: tracks, context: &context) else {
                    continue
                }
                albums.append(values.album)
                owners.append(contentsOf: values.owners)
                let old = oldByID.removeValue(forKey: albumID)
                if old?.album != values.album || old?.owners != Set(values.owners) {
                    chunkChanged.insert(albumID)
                }
            }
            // Albums that lost every track.
            chunkChanged.formUnion(oldByID.keys)
            changed.formUnion(chunkChanged)
            ownerKeys.formUnion(owners.map(\.artistKey))

            if albumIDs != nil {
                // Only what differs is written: a single ingest usually
                // changes one album row, and its owners not at all.
                let emptied = Set(chunk).subtracting(grouped.keys)
                if !emptied.isEmpty {
                    try database.delete(fromTable: AlbumRow.tableName, where: AlbumRow.Properties.albumID.in(Array(emptied)))
                }
                let rewritten = Array(chunkChanged.union(emptied))
                if !rewritten.isEmpty {
                    try database.delete(fromTable: AlbumArtistRow.tableName, where: AlbumArtistRow.Properties.albumID.in(rewritten))
                }
                albums.removeAll { !chunkChanged.contains($0.albumID) }
                owners.removeAll { !chunkChanged.contains($0.albumID) }
            } else {
                try database.delete(fromTable: AlbumRow.tableName)
                try database.delete(fromTable: AlbumArtistRow.tableName)
            }
            if !albums.isEmpty {
                try database.insertOrReplace(albums, intoTable: AlbumRow.tableName)
            }
            if !owners.isEmpty {
                try database.insert(owners, intoTable: AlbumArtistRow.tableName)
            }
        }
        return (changed, ownerKeys)
    }

    /// Writes or deletes the artist rows of these keys (every key when nil).
    /// Returns the keys whose row changed.
    @discardableResult
    func recomputeArtists(_ keys: Set<String>?) throws -> Set<String> {
        var credits: [TrackArtistRow] = []
        var owners: [AlbumArtistRow] = []
        if let keys {
            for chunk in QueryChunking.chunks(of: keys) {
                try credits += database.getObjects(fromTable: TrackArtistRow.tableName, where: TrackArtistRow.Properties.artistKey.in(chunk)) as [TrackArtistRow]
                try owners += database.getObjects(fromTable: AlbumArtistRow.tableName, where: AlbumArtistRow.Properties.artistKey.in(chunk)) as [AlbumArtistRow]
            }
        } else {
            credits = try database.getObjects(fromTable: TrackArtistRow.tableName)
            owners = try database.getObjects(fromTable: AlbumArtistRow.tableName)
        }

        let facts = try trackArtistFacts(forTrackIDs: Set(credits.map(\.trackID)), all: keys == nil)
        let albums = try albumFacts(forAlbumIDs: Set(owners.map(\.albumID)), all: keys == nil)

        var creditsByKey: [String: [BrowseDerivation.ArtistTrackCredit]] = [:]
        for credit in credits {
            guard let fact = facts[credit.trackID] else {
                continue
            }
            creditsByKey[credit.artistKey, default: []].append(BrowseDerivation.ArtistTrackCredit(
                trackID: credit.trackID,
                role: ArtistCreditRole(rawValue: credit.role) ?? .main,
                displayName: credit.displayName,
                albumID: fact.albumID,
                createdAt: fact.createdAt,
                hasArtwork: fact.hasArtwork,
            ))
        }
        var ownedByKey: [String: [BrowseDerivation.ArtistOwnedAlbum]] = [:]
        for owner in owners {
            guard let album = albums[owner.albumID] else {
                continue
            }
            ownedByKey[owner.artistKey, default: []].append(BrowseDerivation.ArtistOwnedAlbum(
                albumID: owner.albumID,
                role: ArtistCreditRole(rawValue: owner.role) ?? .main,
                displayName: owner.displayName,
                year: album.year,
                latestAddedAt: album.latestAddedAt,
                artworkTrackID: album.artworkTrackID,
            ))
        }

        var existing: [String: ArtistRow] = [:]
        if let keys {
            for chunk in QueryChunking.chunks(of: keys) {
                let rows: [ArtistRow] = try database.getObjects(fromTable: ArtistRow.tableName, where: ArtistRow.Properties.artistKey.in(chunk))
                for row in rows {
                    existing[row.artistKey] = row
                }
            }
        } else {
            let rows: [ArtistRow] = try database.getObjects(fromTable: ArtistRow.tableName)
            for row in rows {
                existing[row.artistKey] = row
            }
        }

        let allKeys = keys ?? Set(creditsByKey.keys).union(ownedByKey.keys).union(existing.keys)
        var context = BrowseDerivationContext(knownKeys: [])
        var rows: [ArtistRow] = []
        var removed: [String] = []
        var changed = Set<String>()
        for key in allKeys {
            if let row = BrowseDerivation.artistRow(
                key: key,
                trackCredits: creditsByKey[key] ?? [],
                ownedAlbums: ownedByKey[key] ?? [],
                context: &context,
            ) {
                rows.append(row)
                if existing[key] != row {
                    changed.insert(key)
                }
            } else {
                removed.append(key)
                if existing[key] != nil {
                    changed.insert(key)
                }
            }
        }
        if keys == nil {
            try database.delete(fromTable: ArtistRow.tableName)
        } else {
            for chunk in QueryChunking.chunks(of: removed) {
                try database.delete(fromTable: ArtistRow.tableName, where: ArtistRow.Properties.artistKey.in(chunk))
            }
            rows.removeAll { !changed.contains($0.artistKey) }
        }
        if !rows.isEmpty {
            try database.insertOrReplace(rows, intoTable: ArtistRow.tableName)
        }
        return changed
    }

    // MARK: - Reads inside the transaction

    private struct TrackFacts {
        var albumIDs: Set<String> = []
        var artistKeys: Set<String> = []
        var wholeKeys: Set<String> = []
    }

    /// Album IDs, credited artist keys and whole credit keys of these
    /// tracks as stored now.
    private func trackFacts(forTrackIDs ids: Set<String>) throws -> TrackFacts {
        var facts = TrackFacts()
        for chunk in QueryChunking.chunks(of: ids) {
            let rows = try database.getRows(
                on: [TrackRow.Properties.albumID, TrackKeysRow.Properties.creditKey, TrackKeysRow.Properties.albumCreditKey],
                fromTable: TrackRow.tableName,
                where: TrackRow.Properties.trackID.in(chunk),
            )
            for row in rows where row.count == 3 {
                facts.albumIDs.insert(row[0].stringValue)
                for value in [row[1].stringValue, row[2].stringValue] where !value.isEmpty {
                    facts.wholeKeys.insert(value)
                }
            }
            let keys = try database.getColumn(
                on: TrackArtistRow.Properties.artistKey,
                fromTable: TrackArtistRow.tableName,
                where: TrackArtistRow.Properties.trackID.in(chunk),
            )
            facts.artistKeys.formUnion(keys.map(\.stringValue))
        }
        return facts
    }

    /// Removes from the cached known set the keys no track holds any more.
    private func forgetVanishedKeys(_ candidates: Set<String>) throws -> Bool {
        guard !candidates.isEmpty else {
            return false
        }
        var vanished = Set<String>()
        for key in candidates {
            let count = try database.getValue(
                on: TrackRow.Properties.trackID.count(),
                fromTable: TrackRow.tableName,
                where: TrackKeysRow.Properties.creditKey == key || TrackKeysRow.Properties.albumCreditKey == key,
            ).intValue
            if count == 0 {
                vanished.insert(key)
            }
        }
        guard !vanished.isEmpty else {
            return false
        }
        let current = try knownKeysCache.current(load: loadKnownKeys)
        knownKeysCache.replace(with: current.subtracting(vanished))
        return true
    }

    func loadKnownKeys() throws -> Set<String> {
        var keys = Set<String>()
        for column in [TrackKeysRow.Properties.creditKey, TrackKeysRow.Properties.albumCreditKey] {
            let values = try database.getDistinctColumn(on: column, fromTable: TrackRow.tableName)
            for value in values {
                let key = value.stringValue
                if !key.isEmpty {
                    keys.insert(key)
                }
            }
        }
        return keys
    }

    private func trackRows(forTrackIDs ids: some Collection<String>) throws -> [TrackRow] {
        var rows: [TrackRow] = []
        for chunk in QueryChunking.chunks(of: ids) {
            try rows += database.getObjects(fromTable: TrackRow.tableName, where: TrackRow.Properties.trackID.in(chunk)) as [TrackRow]
        }
        return rows
    }

    private func sourceRows(forTrackIDs ids: some Collection<String>, all: Bool = false) throws -> [String: TrackSourceCreditsRow] {
        var rows: [TrackSourceCreditsRow] = []
        if all {
            rows = try database.getObjects(fromTable: TrackSourceCreditsRow.tableName)
        } else {
            for chunk in QueryChunking.chunks(of: ids) {
                try rows += database.getObjects(
                    fromTable: TrackSourceCreditsRow.tableName,
                    where: TrackSourceCreditsRow.Properties.trackID.in(chunk),
                ) as [TrackSourceCreditsRow]
            }
        }
        return Dictionary(rows.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func creditRows(forTrackIDs ids: some Collection<String>) throws -> [String: [TrackArtistRow]] {
        var result: [String: [TrackArtistRow]] = [:]
        for chunk in QueryChunking.chunks(of: ids) {
            let rows: [TrackArtistRow] = try database.getObjects(
                fromTable: TrackArtistRow.tableName,
                where: TrackArtistRow.Properties.trackID.in(chunk),
            )
            for row in rows {
                result[row.trackID, default: []].append(row)
            }
        }
        return result
    }

    private func storeSources(_ sources: [String: TrackSourceCreditsUpdate]) throws {
        guard !sources.isEmpty else {
            return
        }
        let existing = try sourceRows(forTrackIDs: Array(sources.keys))
        var rows: [TrackSourceCreditsRow] = []
        for (trackID, update) in sources {
            let stored = existing[trackID]
            let row = TrackSourceCreditsRow(
                trackID: trackID,
                artistCredits: TrackSourceCreditsRow.encode(update.artistNames) ?? stored?.artistCredits,
                albumArtistCredits: TrackSourceCreditsRow.encode(update.albumArtistNames) ?? stored?.albumArtistCredits,
            )
            if row != stored, !row.isEmpty {
                rows.append(row)
            }
        }
        if !rows.isEmpty {
            try database.insertOrReplace(rows, intoTable: TrackSourceCreditsRow.tableName)
        }
    }

    private struct ArtistFact {
        let albumID: String
        let createdAt: Date
        let hasArtwork: Bool
    }

    private func trackArtistFacts(forTrackIDs ids: Set<String>, all: Bool) throws -> [String: ArtistFact] {
        let columns: [any ResultColumnConvertible] = [
            TrackRow.Properties.trackID,
            TrackRow.Properties.albumID,
            TrackRow.Properties.createdAt,
            TrackRow.Properties.hasEmbeddedArtwork,
            TrackKeysRow.Properties.artworkCached,
        ]
        var rows: MultiRowsValue = []
        if all {
            rows = try database.getRows(on: columns, fromTable: TrackRow.tableName)
        } else {
            for chunk in QueryChunking.chunks(of: ids) {
                try rows += database.getRows(on: columns, fromTable: TrackRow.tableName, where: TrackRow.Properties.trackID.in(chunk))
            }
        }
        var result: [String: ArtistFact] = [:]
        result.reserveCapacity(rows.count)
        for row in rows where row.count == 5 {
            result[row[0].stringValue] = ArtistFact(
                albumID: row[1].stringValue,
                createdAt: Date(timeIntervalSince1970: row[2].doubleValue),
                hasArtwork: row[3].int64Value != 0 || row[4].int64Value != 0,
            )
        }
        return result
    }

    private func albumFacts(forAlbumIDs ids: Set<String>, all: Bool) throws -> [String: AlbumRow] {
        var rows: [AlbumRow] = []
        if all {
            rows = try database.getObjects(fromTable: AlbumRow.tableName)
        } else {
            for chunk in QueryChunking.chunks(of: ids) {
                try rows += database.getObjects(fromTable: AlbumRow.tableName, where: AlbumRow.Properties.albumID.in(chunk)) as [AlbumRow]
            }
        }
        return Dictionary(rows.map { ($0.albumID, $0) }, uniquingKeysWith: { first, _ in first })
    }
}
