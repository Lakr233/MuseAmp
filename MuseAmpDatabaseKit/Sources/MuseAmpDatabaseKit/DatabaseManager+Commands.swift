//
//  DatabaseManager+Commands.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

@preconcurrency import Combine
import Foundation

public extension DatabaseManager {
    func sendSynchronouslyIfSupported(_ command: LibraryCommand) throws
        -> LibraryCommandResult?
    {
        let stateStore = try requireStateStore()

        func mutatePlaylist(ids: Set<UUID>, _ body: () throws -> Void) rethrows -> LibraryCommandResult {
            try body()
            eventSubject.send(.playlistsChanged(ids: ids))
            return .none
        }

        switch command {
        case let .removeTrack(trackID):
            try removeTrackSynchronously(trackID: trackID)
            return LibraryCommandResult.none
        case let .upsertDownloadJob(job):
            try stateStore.upsertDownload(job)
            return LibraryCommandResult.none
        case let .deleteDownloadJobs(trackIDs):
            try stateStore.deleteDownloads(trackIDs: trackIDs)
            return LibraryCommandResult.none
        case let .createPlaylist(name):
            let playlist = try stateStore.createPlaylist(name: name)
            eventSubject.send(.playlistsChanged(ids: [playlist.id]))
            return .createdPlaylist(playlist)
        case let .renamePlaylist(id, name):
            return try mutatePlaylist(ids: [id]) {
                try stateStore.renamePlaylist(id: id, name: name)
            }
        case let .deletePlaylist(id):
            return try mutatePlaylist(ids: [id]) {
                try stateStore.deletePlaylist(id: id)
            }
        case let .addPlaylistEntry(entry, playlistID):
            return try mutatePlaylist(ids: [playlistID]) {
                try stateStore.addPlaylistEntry(entry, playlistID: playlistID)
            }
        case let .removePlaylistEntry(index, playlistID):
            return try mutatePlaylist(ids: [playlistID]) {
                try stateStore.removePlaylistEntry(index: index, playlistID: playlistID)
            }
        case let .movePlaylistEntry(playlistID, from, to):
            return try mutatePlaylist(ids: [playlistID]) {
                try stateStore.movePlaylistEntry(playlistID: playlistID, from: from, to: to)
            }
        case let .updatePlaylistCover(id, imageData):
            return try mutatePlaylist(ids: [id]) {
                try stateStore.updatePlaylistCover(id: id, imageData: imageData)
            }
        case let .updateEntryLyrics(lyrics, trackID, playlistID):
            return try mutatePlaylist(ids: [playlistID]) {
                try stateStore.updateEntryLyrics(lyrics, trackID: trackID, playlistID: playlistID)
            }
        case let .importLegacyPlaylists(playlists):
            return try mutatePlaylist(ids: Set(playlists.map(\.id))) {
                try stateStore.importLegacyPlaylists(playlists)
            }
        case let .clearPlaylistEntries(playlistID):
            return try mutatePlaylist(ids: [playlistID]) {
                try stateStore.clearPlaylistEntries(playlistID: playlistID)
            }
        case let .duplicatePlaylist(id):
            guard let duplicated = try stateStore.duplicatePlaylist(id: id) else {
                return LibraryCommandResult.none
            }
            eventSubject.send(.playlistsChanged(ids: [id, duplicated.id]))
            return .duplicatedPlaylist(duplicated)
        case .rebuildIndex, .ingestAudioFile:
            return nil
        }
    }

    func sendSynchronously(_ command: LibraryCommand) throws -> LibraryCommandResult {
        if let result = try sendSynchronouslyIfSupported(command) {
            return result
        }

        throw NSError(
            domain: "DatabaseManager",
            code: 4,
            userInfo: [
                NSLocalizedDescriptionKey: String(
                    localized: "Library command requires async send",
                    bundle: .module,
                ),
            ],
        )
    }

    @DatabaseActor
    func send(
        _ command: LibraryCommand,
        progressCallback: (@Sendable (Int, Int) -> Void)? = nil,
    ) async throws -> LibraryCommandResult {
        switch command {
        case let .rebuildIndex(pruneInvalidFiles, forceArtwork):
            return try await rebuildIndex(
                pruneInvalidFiles: pruneInvalidFiles,
                forceArtwork: forceArtwork,
                progressCallback: progressCallback,
            )
        case let .ingestAudioFile(url, metadata):
            let ingested = try await ingestAudioFile(url: url, metadata: metadata)
            return .ingestedTrack(ingested)
        default:
            return try sendSynchronously(command)
        }
    }
}
