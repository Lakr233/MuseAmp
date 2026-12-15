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
    case upsertDownloadJob(DownloadJob)
    case deleteDownloadJobs(trackIDs: [String])
    case createPlaylist(name: String)
    case renamePlaylist(id: UUID, name: String)
    case deletePlaylist(id: UUID)
    case addPlaylistEntry(PlaylistEntry, playlistID: UUID)
    case removePlaylistEntry(index: Int, playlistID: UUID)
    case movePlaylistEntry(playlistID: UUID, from: Int, to: Int)
    case updatePlaylistCover(id: UUID, imageData: Data?)
    case updateEntryLyrics(lyrics: String, trackID: String, playlistID: UUID)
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

public enum LibraryEvent: Sendable, Hashable {
    case indexRebuildFinished(scanned: Int, upserted: Int, deleted: Int)
    case tracksChanged(inserted: [String], updated: [String], deleted: [String])
    case playlistsChanged(ids: Set<UUID>)
    case artworkCacheChanged(trackIDs: Set<String>)
}
