//
//  LibraryCommands.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

public enum LibraryCommand: Sendable {
    case rebuildIndex(pruneInvalidFiles: Bool, forceArtwork: Bool = false)
    case ingestAudioFile(url: URL, metadata: ImportedTrackMetadata)
    case removeTrack(trackID: String)
    /// Removes the files, caches and rows of these tracks; the rows go in one
    /// transaction and the command reports one change.
    case removeTracks(trackIDs: [String])
    case upsertDownloadJob(DownloadJob)
    case deleteDownloadJobs(trackIDs: [String])
    case createPlaylist(name: String)
    case renamePlaylist(id: UUID, name: String)
    case deletePlaylist(id: UUID)
    /// Deletes these playlists and their entries in one transaction.
    case deletePlaylists(ids: Set<UUID>)
    case addPlaylistEntry(PlaylistEntry, playlistID: UUID)
    /// Appends entries in one transaction. An entry ID that already exists
    /// (in any playlist, or earlier in the list) is replaced by a new one.
    /// Throws `PlaylistWriteError.playlistNotFound` for an unknown playlist.
    case addPlaylistEntries([PlaylistEntry], playlistID: UUID)
    /// Inserts entries at `index` in one transaction, each under a new ID;
    /// the entries from `index` on move down. An index out of range is
    /// clamped to `0 ... count` (the end). Throws
    /// `PlaylistWriteError.playlistNotFound` for an unknown playlist.
    case insertPlaylistEntries([PlaylistEntry], at: Int, playlistID: UUID)
    case removePlaylistEntry(index: Int, playlistID: UUID)
    /// Removes the entries with these IDs from the playlist; IDs it does not
    /// hold are ignored.
    case removePlaylistEntries(entryIDs: Set<String>, playlistID: UUID)
    case movePlaylistEntry(playlistID: UUID, from: Int, to: Int)
    /// Moves one entry to `toIndex` (clamped to the last index).
    case movePlaylistEntryByID(entryID: String, toIndex: Int, playlistID: UUID)
    /// Makes the playlist hold exactly these entries, in this order: entries
    /// whose ID the playlist already holds are updated in place (their stored
    /// lyrics and creation date stay), the others are inserted (with a new ID
    /// when theirs belongs to another playlist or repeats), and entries not
    /// listed are deleted. One transaction. Throws
    /// `PlaylistWriteError.playlistNotFound` for an unknown playlist.
    case replacePlaylistEntries([PlaylistEntry], playlistID: UUID)
    case updatePlaylistCover(id: UUID, imageData: Data?)
    /// Deprecated: does nothing. Playlist reads no longer return entry lyrics
    /// and writes leave the stored ones alone; the text lives in
    /// `LyricsCacheStore`.
    case updateEntryLyrics(lyrics: String, trackID: String, playlistID: UUID)
    /// Creates or fully replaces these playlists, rows and entries included.
    /// Destructive: use it for new playlists and imports only.
    case importLegacyPlaylists([Playlist])
    case clearPlaylistEntries(playlistID: UUID)
    case duplicatePlaylist(id: UUID)
}

public enum LibraryCommandResult: Sendable, Hashable {
    case none
    case rebuild(scanned: Int, upserted: Int, deleted: Int, removedInvalidFiles: [RemovedInvalidFile])
    case ingestedTrack(AudioTrackRecord)
    case createdPlaylist(Playlist)
    case duplicatedPlaylist(Playlist)
}

/// Raw events, sent immediately and once per write. Screens should use the
/// coalesced `DatabaseManager.changes` instead.
public enum LibraryEvent: Sendable, Hashable {
    case indexRebuildFinished(scanned: Int, upserted: Int, deleted: Int)
    case tracksChanged(inserted: [String], updated: [String], deleted: [String])
    case playlistsChanged(ids: Set<UUID>)
    case artworkCacheChanged(trackIDs: Set<String>)
    case lyricsCacheChanged(trackIDs: Set<String>)
}

public enum PlaylistWriteError: Error, Sendable, Hashable, CustomStringConvertible {
    /// An entry write named a playlist that does not exist. Nothing was
    /// written.
    case playlistNotFound(UUID)

    public var description: String {
        switch self {
        case let .playlistNotFound(id):
            "playlist not found id=\(id.uuidString)"
        }
    }
}
