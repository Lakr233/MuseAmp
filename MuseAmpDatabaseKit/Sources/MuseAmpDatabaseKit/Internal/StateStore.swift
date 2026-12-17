//
//  StateStore.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
@preconcurrency import WCDBSwift

struct StateStore {
    private static let metaTableName = "state_meta"

    private let database: WCDBSwift.Database

    /// - Parameter corruptionMarker: a file written when WCDB reports
    ///   corruption during use, so the next launch checks the file before
    ///   trusting it. WCDB also keeps backup material for retrieval.
    init(databaseURL: URL, corruptionMarker: URL? = nil) throws {
        database = WCDBSwift.Database(at: databaseURL.path)
        database.setAutoBackup(enable: true)
        if let corruptionMarker {
            database.setNotification(whenCorrupted: { _ in
                FileManager.default.createFile(atPath: corruptionMarker.path, contents: Data())
            })
        }
        try createTablesIfNeeded()
    }

    /// Full scan of the file; slow, so only after a reported corruption.
    func isIntact() -> Bool {
        !database.checkIfCorrupted()
    }

    private func createTablesIfNeeded() throws {
        try database.createTable(Self.metaTableName, of: MetaRow.self)
        try database.createTable(DownloadJobRow.tableName, of: DownloadJobRow.self)
        try database.createTable(PlaylistRow.tableName, of: PlaylistRow.self)
        try database.createTable(PlaylistEntryRow.tableName, of: PlaylistEntryRow.self)
    }

    func schemaVersion() throws -> Int? {
        try database.metaInt(in: Self.metaTableName, for: "schema_version")
    }

    func setSchemaVersion(_ version: Int) throws {
        try database.setMetaValue(String(version), in: Self.metaTableName, for: "schema_version")
    }

    func migrateIfNeeded(from oldVersion: Int?, to newVersion: Int) throws {
        guard oldVersion != newVersion else {
            return
        }
        try setSchemaVersion(newVersion)
    }

    func allDownloads() throws -> [DownloadJob] {
        try fetchDownloads()
    }

    func activeDownloads() throws -> [DownloadJob] {
        try fetchDownloads(
            where: DownloadJobRow.Properties.status.in(DownloadJobStatus.allCases.filter(\.isActive).map(\.rawValue)),
        )
    }

    func failedDownloads() throws -> [DownloadJob] {
        try fetchDownloads(
            where: DownloadJobRow.Properties.status == DownloadJobStatus.failed.rawValue,
        )
    }

    private func fetchDownloads(where condition: (any ExpressionConvertible)? = nil) throws -> [DownloadJob] {
        let rows: [DownloadJobRow] = try database.getObjects(
            fromTable: DownloadJobRow.tableName,
            where: condition,
            orderBy: [DownloadJobRow.Properties.updatedAt.order(.descending)],
        )
        return rows.map { $0.toModel() }
    }

    func upsertDownload(_ job: DownloadJob) throws {
        try database.insertOrReplace(DownloadJobRow(from: job), intoTable: DownloadJobRow.tableName)
    }

    func deleteDownload(trackID: String) throws {
        try database.delete(
            fromTable: DownloadJobRow.tableName,
            where: DownloadJobRow.Properties.trackID == trackID,
        )
    }

    func deleteDownloads(trackIDs: [String]) throws {
        guard !trackIDs.isEmpty else {
            return
        }
        try writeTransaction {
            for trackID in trackIDs {
                try deleteDownload(trackID: trackID)
            }
        }
    }

    func downloadJob(trackID: String) throws -> DownloadJob? {
        let row: DownloadJobRow? = try database.getObject(
            fromTable: DownloadJobRow.tableName,
            where: DownloadJobRow.Properties.trackID == trackID,
            orderBy: [DownloadJobRow.Properties.updatedAt.order(.descending)],
        )
        return row?.toModel()
    }

    // MARK: - Playlist reads

    /// Every playlist, most recently updated first, with its entries. Two
    /// queries; entry lyrics are not loaded.
    func fetchPlaylists() throws -> [Playlist] {
        let rows: [PlaylistRow] = try database.getObjects(
            fromTable: PlaylistRow.tableName,
            orderBy: [PlaylistRow.Properties.updatedAt.order(.descending)],
        )
        let entryRows: [PlaylistEntryListRow] = try database.getObjects(
            fromTable: PlaylistEntryRow.tableName,
            orderBy: [PlaylistEntryListRow.Properties.playlistID.order(.ascending)] + Self.entryOrder,
        )
        var entriesByPlaylist: [String: [PlaylistEntry]] = [:]
        for entryRow in entryRows {
            entriesByPlaylist[entryRow.playlistID, default: []].append(entryRow.toModel())
        }
        return rows.map { $0.toModel(entries: entriesByPlaylist[$0.playlistID] ?? []) }
    }

    func fetchPlaylist(id: UUID) throws -> Playlist? {
        guard let row: PlaylistRow = try database.getObject(
            fromTable: PlaylistRow.tableName,
            where: PlaylistRow.Properties.playlistID == id.uuidString,
        ) else {
            return nil
        }
        let entryRows: [PlaylistEntryListRow] = try database.getObjects(
            fromTable: PlaylistEntryRow.tableName,
            where: PlaylistEntryListRow.Properties.playlistID == row.playlistID,
            orderBy: Self.entryOrder,
        )
        return row.toModel(entries: entryRows.map { $0.toModel() })
    }

    /// Entry order inside a playlist. `rowid` only breaks ties, which the
    /// writers never leave behind.
    private static var entryOrder: [any OrderingTermConvertible] {
        [PlaylistEntryListRow.Properties.position.order(.ascending), Column.rowid().order(.ascending)]
    }

    // MARK: - Playlist writes

    func createPlaylist(id: UUID = UUID(), name: String, coverImageData: Data? = nil) throws -> Playlist {
        let playlist = Playlist(id: id, name: name, coverImageData: coverImageData, entries: [])
        try database.insert(PlaylistRow(from: playlist), intoTable: PlaylistRow.tableName)
        return playlist
    }

    func renamePlaylist(id: UUID, name: String) throws {
        try database.update(
            table: PlaylistRow.tableName,
            on: [PlaylistRow.Properties.name, PlaylistRow.Properties.updatedAt],
            with: [name, Date()],
            where: PlaylistRow.Properties.playlistID == id.uuidString,
        )
    }

    func updatePlaylistCover(id: UUID, imageData: Data?) throws {
        try database.update(
            table: PlaylistRow.tableName,
            on: [PlaylistRow.Properties.coverImageData, PlaylistRow.Properties.updatedAt],
            with: [imageData, Date()],
            where: PlaylistRow.Properties.playlistID == id.uuidString,
        )
    }

    func deletePlaylist(id: UUID) throws {
        try deletePlaylists(ids: [id])
    }

    func deletePlaylists(ids: Set<UUID>) throws {
        let keys = ids.map(\.uuidString)
        guard !keys.isEmpty else {
            return
        }
        try writeTransaction {
            for chunk in QueryChunking.chunks(of: keys) {
                try database.delete(
                    fromTable: PlaylistEntryRow.tableName,
                    where: PlaylistEntryRow.Properties.playlistID.in(chunk),
                )
                try database.delete(
                    fromTable: PlaylistRow.tableName,
                    where: PlaylistRow.Properties.playlistID.in(chunk),
                )
            }
        }
    }

    func addPlaylistEntry(_ entry: PlaylistEntry, playlistID: UUID) throws {
        try addPlaylistEntries([entry], playlistID: playlistID)
    }

    /// Appends the entries in one transaction. Throws
    /// `PlaylistWriteError.playlistNotFound` for an unknown playlist.
    func addPlaylistEntries(_ entries: [PlaylistEntry], playlistID: UUID) throws {
        guard !entries.isEmpty else {
            return
        }
        try writeTransaction {
            try requirePlaylist(id: playlistID)
            var position = try normalizedEntryCount(playlistID: playlistID)
            let entryIDs = try assignEntryIDs(entries.map(\.entryID), playlistID: playlistID, keepingOwnIDs: false)
            for (entry, entryID) in zip(entries, entryIDs) {
                try database.insert(
                    PlaylistEntryRow(entry: entry.withEntryID(entryID), playlistID: playlistID, position: position),
                    intoTable: PlaylistEntryRow.tableName,
                )
                position += 1
            }
            try touchPlaylist(id: playlistID)
        }
    }

    /// Inserts the entries at `index`, clamped to `0 ... count`, in one
    /// transaction: the entries from there on move down by the number
    /// inserted. Each entry gets a new ID, as an append gives it. Throws
    /// `PlaylistWriteError.playlistNotFound` for an unknown playlist.
    func insertPlaylistEntries(_ entries: [PlaylistEntry], at index: Int, playlistID: UUID) throws {
        guard !entries.isEmpty else {
            return
        }
        try writeTransaction {
            try requirePlaylist(id: playlistID)
            let count = try normalizedEntryCount(playlistID: playlistID)
            let start = max(0, min(index, count))
            let entryIDs = try assignEntryIDs(entries.map(\.entryID), playlistID: playlistID, keepingOwnIDs: false)
            if start < count {
                try shiftPositions(playlistID: playlistID, from: start, through: nil, by: entries.count)
            }
            for (offset, (entry, entryID)) in zip(entries, entryIDs).enumerated() {
                try database.insert(
                    PlaylistEntryRow(entry: entry.withEntryID(entryID), playlistID: playlistID, position: start + offset),
                    intoTable: PlaylistEntryRow.tableName,
                )
            }
            try touchPlaylist(id: playlistID)
        }
    }

    func removePlaylistEntry(index: Int, playlistID: UUID) throws {
        try writeTransaction {
            let count = try normalizedEntryCount(playlistID: playlistID)
            guard index >= 0, index < count else {
                return
            }
            try database.delete(
                fromTable: PlaylistEntryRow.tableName,
                where: PlaylistEntryRow.Properties.playlistID == playlistID.uuidString
                    && PlaylistEntryRow.Properties.position == index,
            )
            try shiftPositions(playlistID: playlistID, from: index + 1, through: nil, by: -1)
            try touchPlaylist(id: playlistID)
        }
    }

    /// Removes the entries with these IDs from this playlist; other IDs are
    /// ignored. The remaining entries keep their order.
    func removePlaylistEntries(entryIDs: Set<String>, playlistID: UUID) throws {
        guard !entryIDs.isEmpty else {
            return
        }
        let key = playlistID.uuidString
        try writeTransaction {
            _ = try normalizedEntryCount(playlistID: playlistID)
            var removedPositions: [Int] = []
            for chunk in QueryChunking.chunks(of: entryIDs) {
                let condition = PlaylistEntryRow.Properties.playlistID == key
                    && PlaylistEntryRow.Properties.entryID.in(chunk)
                let rows = try database.getColumn(
                    on: PlaylistEntryRow.Properties.position,
                    fromTable: PlaylistEntryRow.tableName,
                    where: condition,
                )
                guard !rows.isEmpty else {
                    continue
                }
                removedPositions += rows.map(\.intValue)
                try database.delete(fromTable: PlaylistEntryRow.tableName, where: condition)
            }
            guard !removedPositions.isEmpty else {
                return
            }
            // Close each gap: the rows after the i-th removed position move
            // up by i + 1, one statement per removed entry.
            removedPositions.sort()
            for (index, removed) in removedPositions.enumerated() {
                let upper = index + 1 < removedPositions.count ? removedPositions[index + 1] - 1 : nil
                if let upper, upper < removed + 1 {
                    continue
                }
                try shiftPositions(playlistID: playlistID, from: removed + 1, through: upper, by: -(index + 1))
            }
            try touchPlaylist(id: playlistID)
        }
    }

    /// Index-based move with the semantics of the original array rewrite:
    /// `to` may equal the entry count (the end); out-of-range indexes change
    /// nothing.
    func movePlaylistEntry(playlistID: UUID, from: Int, to: Int) throws {
        try writeTransaction {
            let count = try normalizedEntryCount(playlistID: playlistID)
            guard from >= 0, from < count, to >= 0, to <= count else {
                return
            }
            try moveEntry(atPosition: from, toPosition: min(to, count - 1), playlistID: playlistID)
            try touchPlaylist(id: playlistID)
        }
    }

    /// Moves one entry to `toIndex`, clamped to the valid range. An entry ID
    /// the playlist does not hold changes nothing.
    func movePlaylistEntry(entryID: String, toIndex: Int, playlistID: UUID) throws {
        try writeTransaction {
            let count = try normalizedEntryCount(playlistID: playlistID)
            let rows = try database.getRows(
                on: [PlaylistEntryRow.Properties.position],
                fromTable: PlaylistEntryRow.tableName,
                where: PlaylistEntryRow.Properties.playlistID == playlistID.uuidString
                    && PlaylistEntryRow.Properties.entryID == entryID,
            )
            guard count > 0, let from = rows.first?.first?.intValue else {
                return
            }
            try moveEntry(atPosition: from, toPosition: max(0, min(toIndex, count - 1)), playlistID: playlistID)
            try touchPlaylist(id: playlistID)
        }
    }

    /// Makes the playlist hold exactly `entries`, in this order. Entries the
    /// playlist already holds (by entry ID) are updated in place, so their
    /// stored lyrics and creation date stay; the others are inserted, with a
    /// new ID when theirs belongs to another playlist or repeats; entries not
    /// listed are deleted. One transaction. Throws
    /// `PlaylistWriteError.playlistNotFound` for an unknown playlist.
    func replacePlaylistEntries(_ entries: [PlaylistEntry], playlistID: UUID) throws {
        let key = playlistID.uuidString
        try writeTransaction {
            try requirePlaylist(id: playlistID)
            let existingRows: [PlaylistEntryListRow] = try database.getObjects(
                fromTable: PlaylistEntryRow.tableName,
                where: PlaylistEntryListRow.Properties.playlistID == key,
            )
            let existingByID = Dictionary(existingRows.map { ($0.entryID, $0) }, uniquingKeysWith: { first, _ in first })
            let entryIDs = try assignEntryIDs(entries.map(\.entryID), playlistID: playlistID, keepingOwnIDs: true)
            var keptIDs = Set<String>()
            for (position, (entry, entryID)) in zip(entries, entryIDs).enumerated() {
                guard let existing = existingByID[entryID] else {
                    try database.insert(
                        PlaylistEntryRow(entry: entry.withEntryID(entryID), playlistID: playlistID, position: position),
                        intoTable: PlaylistEntryRow.tableName,
                    )
                    continue
                }
                keptIDs.insert(entryID)
                let desired = PlaylistEntryListRow(
                    entry: entry.withEntryID(entryID),
                    playlistID: key,
                    position: position,
                    createdAt: existing.createdAt,
                )
                guard desired != existing else {
                    continue
                }
                try database.update(
                    table: PlaylistEntryRow.tableName,
                    on: PlaylistEntryListRow.updatableProperties,
                    with: desired.updatableValues,
                    where: PlaylistEntryRow.Properties.entryID == entryID,
                )
            }
            let removedIDs = existingByID.keys.filter { !keptIDs.contains($0) }
            for chunk in QueryChunking.chunks(of: removedIDs) {
                try database.delete(
                    fromTable: PlaylistEntryRow.tableName,
                    where: PlaylistEntryRow.Properties.playlistID == key
                        && PlaylistEntryRow.Properties.entryID.in(chunk),
                )
            }
            try touchPlaylist(id: playlistID)
        }
    }

    func clearPlaylistEntries(playlistID: UUID) throws {
        try writeTransaction {
            try database.delete(
                fromTable: PlaylistEntryRow.tableName,
                where: PlaylistEntryRow.Properties.playlistID == playlistID.uuidString,
            )
            try touchPlaylist(id: playlistID)
        }
    }

    /// Creates or fully replaces these playlists: the playlist row and every
    /// entry, lyrics included as given. Destructive; used for new playlists,
    /// imports and duplicates.
    func importLegacyPlaylists(_ playlists: [Playlist]) throws {
        guard !playlists.isEmpty else {
            return
        }
        try writeTransaction {
            for playlist in playlists {
                try database.insertOrReplace(PlaylistRow(from: playlist), intoTable: PlaylistRow.tableName)
                try database.delete(
                    fromTable: PlaylistEntryRow.tableName,
                    where: PlaylistEntryRow.Properties.playlistID == playlist.id.uuidString,
                )
                for (index, entry) in playlist.entries.enumerated() {
                    try database.insert(
                        PlaylistEntryRow(entry: entry, playlistID: playlist.id, position: index, createdAt: playlist.updatedAt),
                        intoTable: PlaylistEntryRow.tableName,
                    )
                }
            }
        }
    }

    func duplicatePlaylist(id: UUID) throws -> Playlist? {
        guard var playlist = try fetchPlaylist(id: id) else {
            return nil
        }
        let duplicatedEntries = playlist.entries.map {
            PlaylistEntry(
                trackID: $0.trackID,
                title: $0.title,
                artistName: $0.artistName,
                albumID: $0.albumID,
                albumTitle: $0.albumTitle,
                artworkURL: $0.artworkURL,
                durationMillis: $0.durationMillis,
                trackNumber: $0.trackNumber,
            )
        }
        playlist = Playlist(
            id: UUID(),
            name: String(
                format: String(localized: "%@ Copy", bundle: .module),
                locale: .current,
                playlist.name,
            ),
            coverImageData: playlist.coverImageData,
            entries: duplicatedEntries,
            createdAt: .init(),
            updatedAt: .init(),
        )
        try importLegacyPlaylists([playlist])
        return playlist
    }

    // MARK: - Playlist write helpers (call inside a transaction)

    /// Runs `body` in one transaction and rethrows the error `body` threw.
    /// WCDB rolls back on any thrown error but then reports the handle's last
    /// SQLite error instead, which loses errors like `playlistNotFound`.
    private func writeTransaction(_ body: @escaping () throws -> Void) throws {
        var thrown: Error?
        do {
            try database.run(transaction: { _ in
                do {
                    try body()
                } catch {
                    thrown = error
                    throw error
                }
            })
        } catch {
            throw thrown ?? error
        }
    }

    private func requirePlaylist(id: UUID) throws {
        let count = try database.getValue(
            on: PlaylistRow.Properties.playlistID.count(),
            fromTable: PlaylistRow.tableName,
            where: PlaylistRow.Properties.playlistID == id.uuidString,
        ).intValue
        guard count > 0 else {
            throw PlaylistWriteError.playlistNotFound(id)
        }
    }

    private func touchPlaylist(id: UUID) throws {
        try database.update(
            table: PlaylistRow.tableName,
            on: PlaylistRow.Properties.updatedAt,
            with: [Date()],
            where: PlaylistRow.Properties.playlistID == id.uuidString,
        )
    }

    /// The playlist's entry count. When the stored positions are not exactly
    /// `0 ..< count` (rows written by something else), they are renumbered in
    /// their current order first, so index-based edits stay correct.
    private func normalizedEntryCount(playlistID: UUID) throws -> Int {
        let key = playlistID.uuidString
        let position = PlaylistEntryRow.Properties.position
        let stats = try database.getRow(
            on: [position.count(), position.count(isDistinct: true), position.min(), position.max()],
            fromTable: PlaylistEntryRow.tableName,
            where: PlaylistEntryRow.Properties.playlistID == key,
        )
        guard stats.count == 4 else {
            return 0
        }
        let count = stats[0].intValue
        guard count > 0 else {
            return 0
        }
        if stats[1].intValue == count, stats[2].intValue == 0, stats[3].intValue == count - 1 {
            return count
        }
        let rows = try database.getRows(
            on: [PlaylistEntryRow.Properties.entryID, position],
            fromTable: PlaylistEntryRow.tableName,
            where: PlaylistEntryRow.Properties.playlistID == key,
            orderBy: Self.entryOrder,
        )
        for (index, row) in rows.enumerated() where row.count == 2 && row[1].intValue != index {
            try database.update(
                table: PlaylistEntryRow.tableName,
                on: position,
                with: [index],
                where: PlaylistEntryRow.Properties.entryID == row[0].stringValue,
            )
        }
        return rows.count
    }

    /// Adds `delta` to the position of every entry in `lower ... upper`
    /// (`upper` nil: to the end), in one statement.
    private func shiftPositions(playlistID: UUID, from lower: Int, through upper: Int?, by delta: Int) throws {
        let position = PlaylistEntryRow.Properties.position
        var condition = PlaylistEntryRow.Properties.playlistID == playlistID.uuidString && position >= lower
        if let upper {
            condition = condition && position <= upper
        }
        let statement = StatementUpdate()
            .update(table: PlaylistEntryRow.tableName)
            .set(position)
            .to(position + delta)
            .where(condition)
        try database.exec(statement)
    }

    /// Moves the entry at `from` to `to`; positions must be `0 ..< count`.
    private func moveEntry(atPosition from: Int, toPosition to: Int, playlistID: UUID) throws {
        let key = playlistID.uuidString
        let rows = try database.getRows(
            on: [PlaylistEntryRow.Properties.entryID],
            fromTable: PlaylistEntryRow.tableName,
            where: PlaylistEntryRow.Properties.playlistID == key && PlaylistEntryRow.Properties.position == from,
        )
        guard let movingID = rows.first?.first?.stringValue, from != to else {
            return
        }
        if from < to {
            try shiftPositions(playlistID: playlistID, from: from + 1, through: to, by: -1)
        } else {
            try shiftPositions(playlistID: playlistID, from: to, through: from - 1, by: 1)
        }
        try database.update(
            table: PlaylistEntryRow.tableName,
            on: PlaylistEntryRow.Properties.position,
            with: [to],
            where: PlaylistEntryRow.Properties.entryID == movingID,
        )
    }

    /// The entry IDs to write. An ID is replaced by a new UUID when it is
    /// empty, repeats earlier in the list, or already exists in another
    /// playlist (`keepingOwnIDs`) or in any playlist (otherwise), because
    /// `entry_id` is the primary key across all playlists.
    private func assignEntryIDs(_ requested: [String], playlistID: UUID, keepingOwnIDs: Bool) throws -> [String] {
        let key = playlistID.uuidString
        var ownerByEntryID: [String: String] = [:]
        for chunk in QueryChunking.chunks(of: requested.filter { !$0.isEmpty }) {
            let rows = try database.getRows(
                on: [PlaylistEntryRow.Properties.entryID, PlaylistEntryRow.Properties.playlistID],
                fromTable: PlaylistEntryRow.tableName,
                where: PlaylistEntryRow.Properties.entryID.in(chunk),
            )
            for row in rows where row.count == 2 {
                ownerByEntryID[row[0].stringValue] = row[1].stringValue
            }
        }
        var used = Set<String>()
        return requested.map { entryID in
            let isTaken = ownerByEntryID[entryID].map { owner in !keepingOwnIDs || owner != key } ?? false
            guard !entryID.isEmpty, !isTaken, used.insert(entryID).inserted else {
                let fresh = UUID().uuidString
                used.insert(fresh)
                return fresh
            }
            return entryID
        }
    }
}
