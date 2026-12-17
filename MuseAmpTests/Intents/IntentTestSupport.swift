//
//  IntentTestSupport.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
@testable import MuseAmpPlayerKit
import Testing

/// A library with real song files and a playback controller on a stub
/// engine: what the App Intents read and drive, without the app.
@MainActor
struct IntentLibraryFixture {
    let sandbox: TestLibrarySandbox
    let database: MusicLibraryDatabase
    let engine: StubPlaybackEngine
    let controller: PlaybackController
    let playHistoryStore: PlayHistoryStore
    let apiClient: APIClient

    var playlistStore: PlaylistStore {
        controller.playlistStore
    }

    var manager: DatabaseManager {
        database.databaseManager
    }

    var actions: IntentPlaybackActions {
        IntentPlaybackActions(playbackController: controller, apiClient: apiClient)
    }

    var lookup: IntentLibraryLookup {
        IntentLibraryLookup(databaseManager: manager, playlistStore: playlistStore, playHistoryStore: playHistoryStore)
    }

    var source: PlaybackSource? {
        controller.latestSnapshot.source
    }

    var queueIDs: [String] {
        controller.latestSnapshot.queue.map(\.id)
    }

    init(tracks: [AudioTrackRecord]) async throws {
        sandbox = TestLibrarySandbox()
        let paths = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try paths.ensureDirectoriesExist()
        database = try sandbox.makeDatabase()
        for track in tracks {
            try await sandbox.ingestTrack(track, into: database)
        }
        try await database.databaseManager.maintainBrowseIndexIfNeeded()
        engine = StubPlaybackEngine()
        playHistoryStore = PlayHistoryStore(fileURL: paths.playHistoryURL)
        controller = PlaybackController(
            database: database,
            metadataReader: EmbeddedMetadataReader(),
            paths: paths,
            playlistStore: PlaylistStore(database: database),
            player: MusicPlayer(engine: engine),
            playHistoryStore: playHistoryStore,
        )
        controller.setUIPublishingSuspended(false)
        apiClient = APIClient(baseURL: AppPreferences.defaultAPIBaseURL)
    }

    /// A playlist of these library songs, in order.
    func makePlaylist(_ name: String, trackIDs: [String]) throws -> Playlist {
        let playlist = playlistStore.createPlaylist(name: name)
        let entries = try trackIDs.map { trackID in
            try #require(database.trackOrNil(byID: trackID)).playlistEntry
        }
        if !entries.isEmpty {
            #expect(playlistStore.addSongs(entries, to: playlist.id))
        }
        return try #require(playlistStore.playlist(for: playlist.id))
    }
}

/// A song for `IntentLibraryFixture`, numbered within its album.
func intentTrack(
    _ trackID: String,
    title: String? = nil,
    artist: String = "Artist",
    album: String = "Album",
    albumID: String = "album-1",
    albumArtist: String? = nil,
    trackNumber: Int = 1,
    createdAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
) -> AudioTrackRecord {
    AudioTrackRecord(
        trackID: trackID,
        albumID: albumID,
        fileExtension: "m4a",
        relativePath: "\(albumID)/\(trackID).m4a",
        fileSizeBytes: 1024,
        fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
        durationSeconds: 180,
        title: title ?? "Song \(trackID)",
        artistName: artist,
        albumTitle: album,
        albumArtistName: albumArtist,
        trackNumber: trackNumber,
        discNumber: 1,
        createdAt: createdAt,
    )
}
