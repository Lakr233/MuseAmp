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

    init(databaseURL: URL) throws {
        database = WCDBSwift.Database(at: databaseURL.path)
        try createTablesIfNeeded()
    }

    private func createTablesIfNeeded() throws {
        try database.create(table: Self.metaTableName, of: MetaRow.self)
        try database.create(table: DownloadJobRow.tableName, of: DownloadJobRow.self)
        try database.create(table: PlaylistRow.tableName, of: PlaylistRow.self)
        try database.create(table: PlaylistEntryRow.tableName, of: PlaylistEntryRow.self)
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
        try database.run(transaction: { _ in
            for trackID in trackIDs {
                try deleteDownload(trackID: trackID)
            }
        })
    }

    func fetchPlaylists() throws -> [Playlist] {
        let rows: [PlaylistRow] = try database.getObjects(
            fromTable: PlaylistRow.tableName,
            orderBy: [PlaylistRow.Properties.updatedAt.order(.descending)],
        )
        return try rows.map(makePlaylist(from:))
    }

    func fetchPlaylist(id: UUID) throws -> Playlist? {
        guard let row: PlaylistRow = try database.getObject(
            fromTable: PlaylistRow.tableName,
            where: PlaylistRow.Properties.playlistID == id.uuidString,
        ) else {
            return nil
        }
        return try makePlaylist(from: row)
    }

    func createPlaylist(id: UUID = UUID(), name: String, coverImageData: Data? = nil) throws -> Playlist {
        let playlist = Playlist(id: id, name: name, coverImageData: coverImageData, entries: [])
        try database.insert(PlaylistRow(from: playlist), intoTable: PlaylistRow.tableName)
        return playlist
    }

    func renamePlaylist(id: UUID, name: String) throws {
        try updatePlaylist(id: id) { $0.name = name }
    }

    func deletePlaylist(id: UUID) throws {
        try database.run(transaction: { _ in
            try database.delete(
                fromTable: PlaylistEntryRow.tableName,
                where: PlaylistEntryRow.Properties.playlistID == id.uuidString,
            )
            try database.delete(
                fromTable: PlaylistRow.tableName,
                where: PlaylistRow.Properties.playlistID == id.uuidString,
            )
        })
    }

    func updatePlaylistCover(id: UUID, imageData: Data?) throws {
        try updatePlaylist(id: id) { $0.coverImageData = imageData }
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

    func updateEntryLyrics(_ lyrics: String, trackID: String, playlistID: UUID) throws {
        try mutatePlaylistEntries(playlistID: playlistID) { entries in
            guard let index = entries.firstIndex(where: { $0.trackID == trackID }) else {
                return false
            }
            entries[index].lyrics = lyrics
            return true
        }
    }

    func clearPlaylistEntries(playlistID: UUID) throws {
        try savePlaylistEntries([], playlistID: playlistID)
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
                lyrics: $0.lyrics,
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

    private func makePlaylist(from row: PlaylistRow) throws -> Playlist {
        let entryRows = try playlistEntryRows(playlistID: row.playlistID)
        return row.toModel(entries: entryRows.map { $0.toModel() })
    }
}
