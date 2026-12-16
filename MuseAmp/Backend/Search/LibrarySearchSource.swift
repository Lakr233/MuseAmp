//
//  LibrarySearchSource.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

/// Where the search index reads the library from. Every call may block and
/// is made off the main actor.
nonisolated protocol LibrarySearchSource: Sendable {
    func allTracks() throws -> [AudioTrackRecord]
    /// Rows for the IDs that still exist; missing IDs are left out.
    func tracks(byIDs trackIDs: Set<String>) throws -> [String: AudioTrackRecord]
    func albums() throws -> [AlbumGroup]
    /// Albums for the IDs that still exist; missing IDs are left out.
    func albums(byIDs albumIDs: Set<String>) throws -> [String: AlbumGroup]
    /// Playlists with their entries (no lyrics).
    func playlists() throws -> [Playlist]
    /// The IDs among `trackIDs` that have stored lyrics, so the index reads
    /// only those files.
    func trackIDsWithLyrics(among trackIDs: [String]) -> Set<String>
    func lyrics(for trackID: String) -> String?
}

/// Reads the library through `DatabaseManager` and its lyrics store.
nonisolated struct DatabaseLibrarySearchSource: LibrarySearchSource {
    let databaseManager: DatabaseManager

    func allTracks() throws -> [AudioTrackRecord] {
        try databaseManager.allTracks()
    }

    func tracks(byIDs trackIDs: Set<String>) throws -> [String: AudioTrackRecord] {
        guard !trackIDs.isEmpty else {
            return [:]
        }
        return try databaseManager.tracks(byIDs: trackIDs)
    }

    func albums() throws -> [AlbumGroup] {
        try databaseManager.listAlbums()
    }

    func albums(byIDs albumIDs: Set<String>) throws -> [String: AlbumGroup] {
        var albums: [String: AlbumGroup] = [:]
        for albumID in albumIDs {
            if let album = try databaseManager.album(albumID: albumID) {
                albums[albumID] = album
            }
        }
        return albums
    }

    func playlists() throws -> [Playlist] {
        try databaseManager.fetchPlaylists()
    }

    func trackIDsWithLyrics(among trackIDs: [String]) -> Set<String> {
        let paths = databaseManager.lyricsCacheStore.paths
        let fileNames: Set<String>
        do {
            fileNames = try Set(FileManager.default.contentsOfDirectory(atPath: paths.lyricsCacheDirectory.path))
        } catch {
            // Unknown: read every file and let missing ones come back nil.
            return Set(trackIDs)
        }
        guard !fileNames.isEmpty else {
            return []
        }
        return Set(trackIDs.filter { fileNames.contains(paths.lyricsCacheURL(for: $0).lastPathComponent) })
    }

    func lyrics(for trackID: String) -> String? {
        databaseManager.lyricsCacheStore.lyrics(for: trackID)
    }
}
