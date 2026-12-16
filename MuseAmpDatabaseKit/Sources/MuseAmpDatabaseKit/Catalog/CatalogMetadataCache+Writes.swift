//
//  CatalogMetadataCache+Writes.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

// DATA 10.7: what each answer does to the stored copy.
// - A full answer merges field by field: a filled value never yields to an
//   empty one. It sets `state = present` and `fetched_at = requestedAt`.
// - An answer to a request older than the stored `fetched_at` is ignored,
//   and so is any answer to a request that started before its server was
//   removed (sign-out), stubs included.
// - A stub (search, a song's album, an artist's album list) only fills
//   empty fields and never touches `is_complete`, `state` or `fetched_at`.
// - Not found keeps fields and lists until the row expires.
// Failures, empty answers and malformed answers never reach these methods:
// the caller writes nothing for them.

public extension CatalogMetadataCache {
    /// A `getAlbum` answer. The track list follows `CatalogListAnswer`:
    /// complete replaces it, partial puts the answer first and keeps stored
    /// songs it lacks, no songs leaves it alone.
    @discardableResult
    func storeAlbum(
        _ album: CatalogAlbumRecord,
        tracks: [CatalogSongRecord],
        server: CatalogServerKey,
        requestedAt: Date,
    ) -> CatalogWriteResult {
        guard !album.albumID.isEmpty else {
            return .ignoredEmptyAnswer
        }
        guard !wasRemoved(server, after: requestedAt) else {
            return .ignoredOlderAnswer
        }
        return withWritableDatabase("storeAlbum") { db in
            var result = CatalogWriteResult.unchanged
            try db.run(transaction: { [self] _ in
                result = try writeFullAlbum(album, tracks: tracks, server: server, requestedAt: requestedAt, db: db)
            })
            return result
        }
    }

    /// `getSong` answers (or songs known as completely as `getSong` would
    /// give them).
    @discardableResult
    func storeSongs(_ songs: [CatalogSongRecord], server: CatalogServerKey, requestedAt: Date) -> CatalogWriteResult {
        let songs = songs.filter { !$0.songID.isEmpty }
        guard !songs.isEmpty else {
            return .ignoredEmptyAnswer
        }
        guard !wasRemoved(server, after: requestedAt) else {
            return .ignoredOlderAnswer
        }
        return withWritableDatabase("storeSongs") { db in
            var result = CatalogWriteResult.unchanged
            try db.run(transaction: { [self] _ in
                try noteServer(server, db: db)
                var outcomes: [CatalogWriteResult] = []
                for song in songs {
                    try outcomes.append(writeFullSong(song, server: server, requestedAt: requestedAt, db: db))
                }
                result = Self.combined(outcomes)
            })
            return result
        }
    }

    /// A `getArtist` answer. `albums` is its album list (nil when only the
    /// header is known); the list follows the same rules as an album's
    /// track list, and each album is stored as a stub.
    @discardableResult
    func storeArtist(
        _ artist: CatalogArtistRecord,
        albums: [CatalogAlbumRecord]?,
        server: CatalogServerKey,
        requestedAt: Date,
    ) -> CatalogWriteResult {
        guard !artist.artistID.isEmpty else {
            return .ignoredEmptyAnswer
        }
        guard !wasRemoved(server, after: requestedAt) else {
            return .ignoredOlderAnswer
        }
        return withWritableDatabase("storeArtist") { db in
            var result = CatalogWriteResult.unchanged
            try db.run(transaction: { [self] _ in
                result = try writeFullArtist(artist, albums: albums, server: server, requestedAt: requestedAt, db: db)
            })
            return result
        }
    }

    /// Albums named by another answer (search, a song's album, an artist's
    /// list). `requestedAt` is when that request started.
    @discardableResult
    func storeAlbumStubs(_ albums: [CatalogAlbumRecord], server: CatalogServerKey, requestedAt: Date) -> CatalogWriteResult {
        storeStubs(albums.filter { !$0.albumID.isEmpty }, server: server, requestedAt: requestedAt, operation: "storeAlbumStubs") { [self] record, db in
            try writeAlbumStub(record, server: server, db: db)
        }
    }

    @discardableResult
    func storeSongStubs(_ songs: [CatalogSongRecord], server: CatalogServerKey, requestedAt: Date) -> CatalogWriteResult {
        storeStubs(songs.filter { !$0.songID.isEmpty }, server: server, requestedAt: requestedAt, operation: "storeSongStubs") { [self] record, db in
            try writeSongStub(record, server: server, db: db)
        }
    }

    @discardableResult
    func storeArtistStubs(_ artists: [CatalogArtistRecord], server: CatalogServerKey, requestedAt: Date) -> CatalogWriteResult {
        storeStubs(artists.filter { !$0.artistID.isEmpty }, server: server, requestedAt: requestedAt, operation: "storeArtistStubs") { [self] record, db in
            try writeArtistStub(record, server: server, db: db)
        }
    }

    /// Subsonic error 70 for this album. Fields and the track list stay
    /// until the row expires; readers see `state == .notFound`.
    @discardableResult
    func markNotFound(album id: String, server: CatalogServerKey, requestedAt: Date) -> CatalogWriteResult {
        markNotFound(CatalogAlbumRow.self, id: id, server: server, requestedAt: requestedAt)
    }

    @discardableResult
    func markNotFound(song id: String, server: CatalogServerKey, requestedAt: Date) -> CatalogWriteResult {
        markNotFound(CatalogSongRow.self, id: id, server: server, requestedAt: requestedAt)
    }

    @discardableResult
    func markNotFound(artist id: String, server: CatalogServerKey, requestedAt: Date) -> CatalogWriteResult {
        markNotFound(CatalogArtistRow.self, id: id, server: server, requestedAt: requestedAt)
    }

    /// Marks a server as in use, so the server limit keeps it.
    func noteServerUsed(_ server: CatalogServerKey) {
        _ = withWritableDatabase("noteServerUsed") { db in
            try noteServer(server, db: db)
            return .unchanged
        }
    }
}

extension CatalogMetadataCache {
    static func combined(_ outcomes: [CatalogWriteResult]) -> CatalogWriteResult {
        if outcomes.contains(.written) {
            return .written
        }
        if outcomes.contains(.unchanged) {
            return .unchanged
        }
        return outcomes.first ?? .unchanged
    }

    func isOlder(_ requestedAt: Date, than fetchedAt: Double?) -> Bool {
        guard let fetchedAt else {
            return false
        }
        return requestedAt.timeIntervalSince1970 < fetchedAt
    }

    func searchText(_ fields: [String]) -> String? {
        guard let folding else {
            return nil
        }
        var seen = Set<String>()
        let folded = fields.map(folding.fold).filter { !$0.isEmpty && seen.insert($0).inserted }
        return folded.isEmpty ? nil : folded.joined(separator: "\n")
    }

    // MARK: Albums

    func writeFullAlbum(
        _ album: CatalogAlbumRecord,
        tracks: [CatalogSongRecord],
        server: CatalogServerKey,
        requestedAt: Date,
        db: WCDBSwift.Database,
    ) throws -> CatalogWriteResult {
        let existing: CatalogAlbumRow? = try db.getObject(
            fromTable: CatalogAlbumRow.tableName,
            where: CatalogAlbumRow.Properties.serverKey == server.rawValue && CatalogAlbumRow.Properties.albumID == album.albumID,
        )
        if isOlder(requestedAt, than: existing?.fetchedAt) {
            return .ignoredOlderAnswer
        }
        try noteServer(server, db: db)
        let now = clock().timeIntervalSince1970
        let storedList = try trackList(album.albumID, server: server, db: db)

        var seenTracks = Set<String>()
        let validTracks = tracks.filter { !$0.songID.isEmpty && seenTracks.insert($0.songID).inserted }
        let answer = CatalogListAnswer.classify(expectedCount: album.songCount, receivedCount: validTracks.count)
        let newList = answer.merged(received: validTracks.map(\.songID), stored: storedList)

        var row = existing ?? CatalogAlbumRow.new(album, server: server.rawValue, now: now)
        let mergedRecord = album.filling(from: existing?.record ?? album)
        row = row.replacingContent(with: mergedRecord)
        row.state = CatalogEntityState.present.rawValue
        switch answer {
        case .complete:
            row.isComplete = true
            row.fetchedAt = requestedAt.timeIntervalSince1970
        case .partial:
            row.isComplete = false
            row.fetchedAt = requestedAt.timeIntervalSince1970
        case .empty:
            // A header without songs proves the album exists, nothing more:
            // the list, its completeness and the refresh time stay.
            break
        }
        row.accessedAt = now
        row.searchText = searchText(mergedRecord.searchFields)

        var changed = existing.map { !$0.hasSameContent(as: row) } ?? true
        try db.insertOrReplace(row, intoTable: CatalogAlbumRow.tableName)
        if existing == nil {
            counts.albums += 1
        }
        try writeArtistKeys(for: row, server: server, db: db)

        if newList != storedList {
            try replaceTrackList(album.albumID, with: newList, server: server, db: db)
            changed = true
        }
        for track in validTracks {
            var track = track
            track.albumID = CatalogFieldMerge.text(track.albumID, album.albumID)
            track.albumTitle = CatalogFieldMerge.text(track.albumTitle, mergedRecord.title)
            if try writeFullSong(track, server: server, requestedAt: requestedAt, db: db) == .written {
                changed = true
            }
        }
        return changed ? .written : .unchanged
    }

    func writeAlbumStub(_ record: CatalogAlbumRecord, server: CatalogServerKey, db: WCDBSwift.Database) throws -> CatalogWriteResult {
        let existing: CatalogAlbumRow? = try db.getObject(
            fromTable: CatalogAlbumRow.tableName,
            where: CatalogAlbumRow.Properties.serverKey == server.rawValue && CatalogAlbumRow.Properties.albumID == record.albumID,
        )
        let now = clock().timeIntervalSince1970
        var row: CatalogAlbumRow
        if let existing {
            let merged = existing.record.filling(from: record)
            row = existing.replacingContent(with: merged)
            row.searchText = searchText(merged.searchFields)
        } else {
            row = CatalogAlbumRow.new(record, server: server.rawValue, now: now)
            row.searchText = searchText(record.searchFields)
            counts.albums += 1
        }
        row.stubSeenAt = now
        let changed = existing.map { !$0.hasSameContent(as: row) } ?? true
        try db.insertOrReplace(row, intoTable: CatalogAlbumRow.tableName)
        if changed {
            try writeArtistKeys(for: row, server: server, db: db)
        }
        return changed ? .written : .unchanged
    }

    func trackList(_ albumID: String, server: CatalogServerKey, db: WCDBSwift.Database) throws -> [String] {
        let rows: [CatalogAlbumTrackRow] = try db.getObjects(
            fromTable: CatalogAlbumTrackRow.tableName,
            where: CatalogAlbumTrackRow.Properties.serverKey == server.rawValue && CatalogAlbumTrackRow.Properties.albumID == albumID,
            orderBy: [CatalogAlbumTrackRow.Properties.position.order(.ascending)],
        )
        return rows.map(\.songID)
    }

    func replaceTrackList(_ albumID: String, with songIDs: [String], server: CatalogServerKey, db: WCDBSwift.Database) throws {
        try db.delete(
            fromTable: CatalogAlbumTrackRow.tableName,
            where: CatalogAlbumTrackRow.Properties.serverKey == server.rawValue && CatalogAlbumTrackRow.Properties.albumID == albumID,
        )
        let rows = songIDs.enumerated().map { position, songID in
            CatalogAlbumTrackRow(serverKey: server.rawValue, albumID: albumID, position: position, songID: songID)
        }
        if !rows.isEmpty {
            try db.insert(rows, intoTable: CatalogAlbumTrackRow.tableName)
        }
    }

    /// The whole credit's key and each main credit's key, so the album shows
    /// on every owner's page.
    func writeArtistKeys(for row: CatalogAlbumRow, server: CatalogServerKey, db: WCDBSwift.Database) throws {
        let credits = CatalogCreditCoding.decode(row.artistsJSON)
        let parse = ArtistCreditParser.parse(
            row.artistName,
            explicitNames: credits.isEmpty ? nil : credits.map(\.name),
            knownKeys: [],
        )
        var keys = Set(parse.credits.filter { $0.role == .main }.map(\.key))
        keys.insert(row.artistKey)
        keys.remove("")
        try db.delete(
            fromTable: CatalogAlbumArtistKeyRow.tableName,
            where: CatalogAlbumArtistKeyRow.Properties.serverKey == server.rawValue && CatalogAlbumArtistKeyRow.Properties.albumID == row.albumID,
        )
        let rows = keys.sorted().map { CatalogAlbumArtistKeyRow(serverKey: server.rawValue, artistKey: $0, albumID: row.albumID) }
        if !rows.isEmpty {
            try db.insertOrReplace(rows, intoTable: CatalogAlbumArtistKeyRow.tableName)
        }
    }

    // MARK: Songs

    func writeFullSong(_ song: CatalogSongRecord, server: CatalogServerKey, requestedAt: Date, db: WCDBSwift.Database) throws -> CatalogWriteResult {
        let existing: CatalogSongRow? = try db.getObject(
            fromTable: CatalogSongRow.tableName,
            where: CatalogSongRow.Properties.serverKey == server.rawValue && CatalogSongRow.Properties.songID == song.songID,
        )
        if isOlder(requestedAt, than: existing?.fetchedAt) {
            return .ignoredOlderAnswer
        }
        let now = clock().timeIntervalSince1970
        let merged = song.filling(from: existing?.record ?? song)
        var row = (existing ?? CatalogSongRow.new(song, server: server.rawValue, now: now)).replacingContent(with: merged)
        row.state = CatalogEntityState.present.rawValue
        row.fetchedAt = requestedAt.timeIntervalSince1970
        row.accessedAt = now
        row.searchText = searchText(merged.searchFields)
        let changed = existing.map { !$0.hasSameContent(as: row) } ?? true
        try db.insertOrReplace(row, intoTable: CatalogSongRow.tableName)
        if existing == nil {
            counts.songs += 1
        }
        return changed ? .written : .unchanged
    }

    func writeSongStub(_ record: CatalogSongRecord, server: CatalogServerKey, db: WCDBSwift.Database) throws -> CatalogWriteResult {
        let existing: CatalogSongRow? = try db.getObject(
            fromTable: CatalogSongRow.tableName,
            where: CatalogSongRow.Properties.serverKey == server.rawValue && CatalogSongRow.Properties.songID == record.songID,
        )
        let now = clock().timeIntervalSince1970
        var row: CatalogSongRow
        if let existing {
            let merged = existing.record.filling(from: record)
            row = existing.replacingContent(with: merged)
            row.searchText = searchText(merged.searchFields)
        } else {
            row = CatalogSongRow.new(record, server: server.rawValue, now: now)
            row.searchText = searchText(record.searchFields)
            counts.songs += 1
        }
        row.stubSeenAt = now
        let changed = existing.map { !$0.hasSameContent(as: row) } ?? true
        try db.insertOrReplace(row, intoTable: CatalogSongRow.tableName)
        return changed ? .written : .unchanged
    }

    // MARK: Artists

    func writeFullArtist(
        _ artist: CatalogArtistRecord,
        albums: [CatalogAlbumRecord]?,
        server: CatalogServerKey,
        requestedAt: Date,
        db: WCDBSwift.Database,
    ) throws -> CatalogWriteResult {
        let existing: CatalogArtistRow? = try db.getObject(
            fromTable: CatalogArtistRow.tableName,
            where: CatalogArtistRow.Properties.serverKey == server.rawValue && CatalogArtistRow.Properties.artistID == artist.artistID,
        )
        if isOlder(requestedAt, than: existing?.fetchedAt) {
            return .ignoredOlderAnswer
        }
        try noteServer(server, db: db)
        let now = clock().timeIntervalSince1970
        let storedList = try albumList(artist.artistID, server: server, db: db)

        var seenAlbums = Set<String>()
        let validAlbums = (albums ?? []).filter { !$0.albumID.isEmpty && seenAlbums.insert($0.albumID).inserted }
        let answer: CatalogListAnswer = albums == nil
            ? .empty
            : CatalogListAnswer.classify(expectedCount: artist.albumCount, receivedCount: validAlbums.count)
        let newList = answer.merged(received: validAlbums.map(\.albumID), stored: storedList)

        let merged = artist.filling(from: existing?.record ?? artist)
        var row = (existing ?? CatalogArtistRow.new(artist, server: server.rawValue, now: now)).replacingContent(with: merged)
        row.state = CatalogEntityState.present.rawValue
        row.fetchedAt = requestedAt.timeIntervalSince1970
        switch answer {
        case .complete:
            row.isComplete = true
        case .partial:
            row.isComplete = false
        case .empty:
            break
        }
        row.accessedAt = now
        row.searchText = searchText(merged.searchFields)
        var changed = existing.map { !$0.hasSameContent(as: row) } ?? true
        try db.insertOrReplace(row, intoTable: CatalogArtistRow.tableName)
        if existing == nil {
            counts.artists += 1
        }

        for album in validAlbums where try writeAlbumStub(album, server: server, db: db) == .written {
            changed = true
        }
        if newList != storedList {
            try db.delete(
                fromTable: CatalogArtistAlbumRow.tableName,
                where: CatalogArtistAlbumRow.Properties.serverKey == server.rawValue && CatalogArtistAlbumRow.Properties.artistID == artist.artistID,
            )
            let rows = newList.enumerated().map { position, albumID in
                CatalogArtistAlbumRow(serverKey: server.rawValue, artistID: artist.artistID, position: position, albumID: albumID)
            }
            if !rows.isEmpty {
                try db.insert(rows, intoTable: CatalogArtistAlbumRow.tableName)
            }
            changed = true
        }
        return changed ? .written : .unchanged
    }

    func albumList(_ artistID: String, server: CatalogServerKey, db: WCDBSwift.Database) throws -> [String] {
        let rows: [CatalogArtistAlbumRow] = try db.getObjects(
            fromTable: CatalogArtistAlbumRow.tableName,
            where: CatalogArtistAlbumRow.Properties.serverKey == server.rawValue && CatalogArtistAlbumRow.Properties.artistID == artistID,
            orderBy: [CatalogArtistAlbumRow.Properties.position.order(.ascending)],
        )
        return rows.map(\.albumID)
    }

    func writeArtistStub(_ record: CatalogArtistRecord, server: CatalogServerKey, db: WCDBSwift.Database) throws -> CatalogWriteResult {
        let existing: CatalogArtistRow? = try db.getObject(
            fromTable: CatalogArtistRow.tableName,
            where: CatalogArtistRow.Properties.serverKey == server.rawValue && CatalogArtistRow.Properties.artistID == record.artistID,
        )
        let now = clock().timeIntervalSince1970
        var row: CatalogArtistRow
        if let existing {
            let merged = existing.record.filling(from: record)
            row = existing.replacingContent(with: merged)
            row.searchText = searchText(merged.searchFields)
        } else {
            row = CatalogArtistRow.new(record, server: server.rawValue, now: now)
            row.searchText = searchText(record.searchFields)
            counts.artists += 1
        }
        row.stubSeenAt = now
        let changed = existing.map { !$0.hasSameContent(as: row) } ?? true
        try db.insertOrReplace(row, intoTable: CatalogArtistRow.tableName)
        return changed ? .written : .unchanged
    }

    // MARK: Shared

    func storeStubs<Record>(
        _ records: [Record],
        server: CatalogServerKey,
        requestedAt: Date,
        operation: String,
        write: @escaping (Record, WCDBSwift.Database) throws -> CatalogWriteResult,
    ) -> CatalogWriteResult {
        guard !records.isEmpty else {
            return .ignoredEmptyAnswer
        }
        guard !wasRemoved(server, after: requestedAt) else {
            return .ignoredOlderAnswer
        }
        return withWritableDatabase(operation) { db in
            var result = CatalogWriteResult.unchanged
            try db.run(transaction: { [self] _ in
                try noteServer(server, db: db)
                var outcomes: [CatalogWriteResult] = []
                for record in records {
                    try outcomes.append(write(record, db))
                }
                result = Self.combined(outcomes)
            })
            return result
        }
    }

    func markNotFound<Row: CatalogServerScopedRow & TableCodable>(
        _: Row.Type,
        id: String,
        server: CatalogServerKey,
        requestedAt: Date,
    ) -> CatalogWriteResult {
        guard !id.isEmpty else {
            return .ignoredEmptyAnswer
        }
        guard !wasRemoved(server, after: requestedAt) else {
            return .ignoredOlderAnswer
        }
        return withWritableDatabase("markNotFound") { db in
            let existing: Row? = try db.getObject(
                fromTable: Row.tableName,
                where: Row.serverKeyProperty == server.rawValue && Row.idProperty == id,
            )
            guard let existing else {
                return .unchanged
            }
            if isOlder(requestedAt, than: existing.fetchedAtValue) {
                return .ignoredOlderAnswer
            }
            try db.update(
                table: Row.tableName,
                on: Row.stateProperty, Row.fetchedAtProperty,
                with: [CatalogEntityState.notFound.rawValue, requestedAt.timeIntervalSince1970],
                where: Row.serverKeyProperty == server.rawValue && Row.idProperty == id,
            )
            return existing.stateValue == CatalogEntityState.notFound.rawValue ? .unchanged : .written
        }
    }
}
