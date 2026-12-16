//
//  LegacyPlaylistWriter.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
@preconcurrency import WCDBSwift

/// The playlist write path as it was before incremental writes (e31c6d2,
/// `StateStore`): every edit reads the playlist's entries with their lyrics,
/// deletes them all and inserts them again in one transaction. Kept only as
/// the reference the incremental writer is compared against.
struct LegacyPlaylistWriter {
    let database: WCDBSwift.Database

    init(databaseURL: URL) throws {
        database = WCDBSwift.Database(at: databaseURL.path)
        try database.create(table: PlaylistRow.tableName, of: PlaylistRow.self)
        try database.create(table: PlaylistEntryRow.tableName, of: PlaylistEntryRow.self)
    }

    func addPlaylistEntry(_ entry: PlaylistEntry, playlistID: UUID) throws {
        try mutatePlaylistEntries(playlistID: playlistID) { entries in
            entries.append(PlaylistEntryRow(entry: entry, playlistID: playlistID, position: entries.count))
            return true
        }
    }

    func removePlaylistEntry(index: Int, playlistID: UUID) throws {
        try mutatePlaylistEntries(playlistID: playlistID) { entries in
            guard entries.indices.contains(index) else {
                return false
            }
            entries.remove(at: index)
            return true
        }
    }

    func movePlaylistEntry(playlistID: UUID, from: Int, to: Int) throws {
        try mutatePlaylistEntries(playlistID: playlistID) { entries in
            guard entries.indices.contains(from), entries.indices.contains(to) || to == entries.count else {
                return false
            }
            let row = entries.remove(at: from)
            entries.insert(row, at: max(0, min(to, entries.count)))
            return true
        }
    }

    func importLegacyPlaylists(_ playlists: [Playlist]) throws {
        guard !playlists.isEmpty else {
            return
        }
        try database.run(transaction: { _ in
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
        })
    }

    /// The old reader: entries with their lyrics, in position order.
    func fetchPlaylist(id: UUID) throws -> Playlist? {
        guard let row: PlaylistRow = try database.getObject(
            fromTable: PlaylistRow.tableName,
            where: PlaylistRow.Properties.playlistID == id.uuidString,
        ) else {
            return nil
        }
        return try row.toModel(entries: playlistEntryRows(playlistID: row.playlistID).map { $0.toModel() })
    }

    private func updatePlaylist(id: UUID, _ mutate: (inout PlaylistRow) -> Void) throws {
        guard var row: PlaylistRow = try database.getObject(
            fromTable: PlaylistRow.tableName,
            where: PlaylistRow.Properties.playlistID == id.uuidString,
        ) else {
            return
        }
        mutate(&row)
        row.updatedAt = .init()
        try database.insertOrReplace(row, intoTable: PlaylistRow.tableName)
    }

    private func mutatePlaylistEntries(playlistID: UUID, _ mutate: (inout [PlaylistEntryRow]) -> Bool) throws {
        var entries = try playlistEntryRows(playlistID: playlistID.uuidString)
        guard mutate(&entries) else {
            return
        }
        try savePlaylistEntries(entries, playlistID: playlistID)
    }

    private func playlistEntryRows(playlistID: String) throws -> [PlaylistEntryRow] {
        try database.getObjects(
            fromTable: PlaylistEntryRow.tableName,
            where: PlaylistEntryRow.Properties.playlistID == playlistID,
            orderBy: [PlaylistEntryRow.Properties.position.order(.ascending)],
        )
    }

    private func savePlaylistEntries(_ rows: [PlaylistEntryRow], playlistID: UUID) throws {
        try database.run(transaction: { _ in
            try database.delete(
                fromTable: PlaylistEntryRow.tableName,
                where: PlaylistEntryRow.Properties.playlistID == playlistID.uuidString,
            )
            for (index, var row) in rows.enumerated() {
                row.position = index
                try database.insert(row, intoTable: PlaylistEntryRow.tableName)
            }
            try updatePlaylist(id: playlistID) { _ in }
        })
    }
}

/// Everything stored for one entry except its creation date, which the two
/// writers set differently by design.
struct StoredEntry: Equatable, CustomStringConvertible {
    let entryID: String
    let playlistID: String
    let trackID: String
    let title: String
    let artistName: String
    let albumID: String?
    let albumTitle: String?
    let artworkURL: String?
    let durationMillis: Int?
    let trackNumber: Int?
    let lyrics: String?
    let position: Int

    var description: String {
        "\(position):\(entryID.prefix(8)):\(trackID):\(title):\(lyrics ?? "-")"
    }

    /// Every stored entry, ordered by playlist and position.
    static func all(in database: WCDBSwift.Database) throws -> [StoredEntry] {
        let rows: [PlaylistEntryRow] = try database.getObjects(
            fromTable: PlaylistEntryRow.tableName,
            orderBy: [
                PlaylistEntryRow.Properties.playlistID.order(.ascending),
                PlaylistEntryRow.Properties.position.order(.ascending),
            ],
        )
        return rows.map {
            StoredEntry(
                entryID: $0.entryID,
                playlistID: $0.playlistID,
                trackID: $0.trackID,
                title: $0.title,
                artistName: $0.artistName,
                albumID: $0.albumID,
                albumTitle: $0.albumTitle,
                artworkURL: $0.artworkURL,
                durationMillis: $0.durationMillis,
                trackNumber: $0.trackNumber,
                lyrics: $0.lyrics,
                position: $0.position,
            )
        }
    }
}

enum WriteFailureInjection {
    /// The track ID whose insert or update SQLite aborts.
    static let failingTrackID = "boom"

    /// Installs triggers that abort any insert or update of an entry whose
    /// track ID is `failingTrackID`, so a multi-row write fails half way
    /// inside SQLite itself.
    static func install(in database: WCDBSwift.Database) throws {
        for (name, isInsert) in [("inject_insert_failure", true), ("inject_update_failure", false)] {
            let trigger = StatementCreateTrigger().create(trigger: name).ifNotExists().before()
            if isInsert {
                trigger.insert()
            } else {
                trigger.update()
            }
            trigger
                .on(table: PlaylistEntryRow.tableName)
                .forEachRow()
                .when(Column(named: "track_id").in(table: "NEW") == failingTrackID)
                // WCDB prints the message verbatim, so it carries its own quotes.
                .execute(StatementSelect().select(Expression(with: RaiseFunction().abort(with: "'injected failure'"))))
            try database.exec(trigger)
        }
    }
}
