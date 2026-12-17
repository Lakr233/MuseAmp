//
//  IntentDownloadActionsTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// Download Playlist and Download Album: what they queue, what they say,
/// and when they refuse. No test lets a download start: the network is
/// cellular or not reported yet, and both hold new downloads back.
@MainActor
struct IntentDownloadActionsTests {
    private static let library = [
        intentTrack("here", title: "Here", album: "First Light", albumID: "al-1", trackNumber: 1),
    ]

    @Test
    func `a playlist queues only its songs that are not here`() async throws {
        let setup = try await Setup()
        let playlist = try setup.playlist(["here", "remote-1", "remote-2"])

        let outcome = try await setup.actions.downloadPlaylist(id: playlist.id)

        #expect(outcome == .started(count: 2))
        #expect(Set(setup.manager.tasks.keys) == ["remote-1", "remote-2"])
        #expect(setup.manager.tasks["remote-1"]?.albumID == "al-remote")

        // Asked again, everything is downloaded or downloading.
        await #expect(throws: IntentFailure.nothingToDownload) {
            try await setup.actions.downloadPlaylist(id: playlist.id)
        }
    }

    @Test
    func `on cellular the songs wait for Wi-Fi as in the app`() async throws {
        let setup = try await Setup()
        setup.monitor.handlePathUpdate(.cellular)
        let playlist = try setup.playlist(["remote-1"])

        let outcome = try await setup.actions.downloadPlaylist(id: playlist.id)

        #expect(outcome == .waitingForWiFi(count: 1))
        #expect(setup.manager.tasks["remote-1"]?.state == .waitingForNetwork)
    }

    @Test
    func `a playlist download refuses without a server, offline, or with nothing to get`() async throws {
        let unconfigured = try await Setup(configured: false)
        let remote = try unconfigured.playlist(["remote-1"])
        await #expect(throws: IntentFailure.serverNotConfigured) {
            try await unconfigured.actions.downloadPlaylist(id: remote.id)
        }
        #expect(unconfigured.manager.tasks.isEmpty)

        let setup = try await Setup()
        setup.monitor.handlePathUpdate(.none)
        let offline = try setup.playlist(["remote-1"])
        await #expect(throws: IntentFailure.offline) {
            try await setup.actions.downloadPlaylist(id: offline.id)
        }
        // What is here is known without a network.
        let downloaded = try setup.playlist(["here"])
        await #expect(throws: IntentFailure.nothingToDownload) {
            try await setup.actions.downloadPlaylist(id: downloaded.id)
        }
        let empty = try setup.playlist([])
        await #expect(throws: IntentFailure.emptyPlaylist) {
            try await setup.actions.downloadPlaylist(id: empty.id)
        }
        await #expect(throws: IntentFailure.playlistNotFound) {
            try await setup.actions.downloadPlaylist(id: UUID())
        }
        #expect(setup.manager.tasks.isEmpty)
    }

    @Test
    func `an album queues the songs the server lists that are not here`() async throws {
        let album = Self.album(songIDs: ["here", "remote-1", "remote-2"], refresh: .updated)
        let setup = try await Setup(albums: FixedAlbumUpdates(album))

        let outcome = try await setup.actions.downloadAlbum(id: "al-1")

        #expect(outcome == .started(count: 2))
        #expect(Set(setup.manager.tasks.keys) == ["remote-1", "remote-2"])
        #expect(setup.manager.tasks["remote-2"]?.albumID == "al-1")
        await #expect(throws: IntentFailure.nothingToDownload) {
            try await setup.actions.downloadAlbum(id: "al-1")
        }
    }

    @Test
    func `an album the server did not list is not called downloaded`() async throws {
        let unreachable = try await Setup(albums: FixedAlbumUpdates(Self.album(songIDs: ["here"], refresh: .failed(.unreachable))))
        await #expect(throws: IntentFailure.serverUnreachable) {
            try await unreachable.actions.downloadAlbum(id: "al-1")
        }

        let gone = try await Setup(albums: FixedAlbumUpdates(Self.album(songIDs: [], refresh: .notFound)))
        await #expect(throws: IntentFailure.albumNotFound) {
            try await gone.actions.downloadAlbum(id: "al-1")
        }

        let complete = try await Setup(albums: FixedAlbumUpdates(Self.album(songIDs: ["here"], refresh: .unchanged)))
        await #expect(throws: IntentFailure.nothingToDownload) {
            try await complete.actions.downloadAlbum(id: "al-1")
        }
    }

    @Test
    func `an album the stored server list shows downloaded is said so offline`() async throws {
        var stored = Self.album(songIDs: ["here"], refresh: .skipped)
        stored.serverState = .present
        // The server step would fail: it is never reached.
        let setup = try await Setup(albums: FixedAlbumUpdates(
            Self.album(songIDs: ["here", "remote-1"], refresh: .failed(.offline)),
            stored: stored,
        ))
        setup.monitor.handlePathUpdate(.none)

        await #expect(throws: IntentFailure.nothingToDownload) {
            try await setup.actions.downloadAlbum(id: "al-1")
        }
    }

    @Test
    func `an album known only in part still needs the network`() async throws {
        // The library has one song; the stored answer counts two.
        var partial = Self.album(songIDs: ["here"], refresh: .skipped)
        partial.serverState = .present
        partial.serverTrackCount = 2
        let setup = try await Setup(albums: FixedAlbumUpdates(nil, stored: partial))
        setup.monitor.handlePathUpdate(.none)
        await #expect(throws: IntentFailure.offline) {
            try await setup.actions.downloadAlbum(id: "al-1")
        }

        // Library rows without a stored answer may not be the whole album.
        let unknown = try await Setup(albums: FixedAlbumUpdates(nil, stored: Self.album(songIDs: ["here"], refresh: .skipped)))
        unknown.monitor.handlePathUpdate(.none)
        await #expect(throws: IntentFailure.offline) {
            try await unknown.actions.downloadAlbum(id: "al-1")
        }
    }

    // MARK: - Helpers

    /// A library with one downloaded song, a server set up, and a network
    /// the system has not reported yet.
    @MainActor
    private struct Setup {
        let fixture: IntentLibraryFixture
        let monitor: NetworkMonitor
        let manager: DownloadManager
        let actions: IntentDownloadActions

        init(configured: Bool = true, albums: any AlbumUpdatesProviding = FixedAlbumUpdates(nil)) async throws {
            fixture = try await IntentLibraryFixture(tracks: IntentDownloadActionsTests.library)
            monitor = NetworkMonitor(startsMonitoring: false)
            let apiClient: APIClient = if configured {
                try APIClient(baseURL: #require(URL(string: "https://music.example.com/rest")))
            } else {
                fixture.apiClient
            }
            manager = makeDownloadManager(fixture: fixture, networkMonitor: monitor, apiClient: apiClient)
            actions = IntentDownloadActions(
                playlistStore: fixture.playlistStore,
                downloadManager: manager,
                apiClient: apiClient,
                albums: albums,
                networkReportWait: .zero,
            )
        }

        /// Songs in the library keep their rows; others come from album
        /// "al-remote" on the server.
        func playlist(_ trackIDs: [String]) throws -> Playlist {
            let store = fixture.playlistStore
            let playlist = store.createPlaylist(name: "Downloads \(trackIDs.count)")
            let entries = trackIDs.map { trackID in
                if let track = fixture.database.trackOrNil(byID: trackID) {
                    return track.playlistEntry
                }
                return PlaylistEntry(trackID: trackID, title: trackID, artistName: "Remote", albumID: "al-remote", albumTitle: "Far")
            }
            if !entries.isEmpty {
                #expect(store.addSongs(entries, to: playlist.id))
            }
            return try #require(store.playlist(for: playlist.id))
        }
    }

    private static func album(songIDs: [String], refresh: CatalogRefreshOutcome) -> ResolvedAlbum {
        ResolvedAlbum(
            reference: AlbumReference(albumID: "al-1"),
            albumID: "al-1",
            title: "First Light",
            artistLine: "Artist",
            artists: [],
            isCompilation: false,
            artwork: nil,
            year: nil,
            genre: nil,
            tracks: songIDs.map { songID in
                ResolvedAlbumTrack(
                    songID: songID,
                    occurrence: 0,
                    title: songID,
                    artistName: "Artist",
                    credits: [],
                    discNumber: 1,
                    trackNumber: nil,
                    durationSeconds: 200,
                    isExplicit: false,
                    isDownloaded: songID == "here",
                    artwork: nil,
                    localRecord: nil,
                    catalogSong: nil,
                )
            },
            serverTrackCount: songIDs.count,
            serverState: nil,
            availability: .available,
            sources: [.server],
            refresh: refresh,
        )
    }
}

/// Gives one album, or nothing, and finishes; `stored` is what the
/// library and the stored server answers give without asking the server.
final nonisolated class FixedAlbumUpdates: AlbumUpdatesProviding {
    let album: ResolvedAlbum?
    let stored: ResolvedAlbum?

    init(_ album: ResolvedAlbum?, stored: ResolvedAlbum? = nil) {
        self.album = album
        self.stored = stored
    }

    func albumUpdates(for _: AlbumReference, refresh _: CatalogRefreshPolicy) -> AsyncStream<ResolvedAlbum> {
        let album = album
        return AsyncStream { continuation in
            if let album {
                continuation.yield(album)
            }
            continuation.finish()
        }
    }

    func storedAlbum(for reference: AlbumReference) async -> ResolvedAlbum {
        stored ?? ResolvedAlbum(
            reference: reference,
            albumID: reference.albumID,
            title: "",
            artistLine: "",
            artists: [],
            isCompilation: false,
            artwork: nil,
            year: nil,
            genre: nil,
            tracks: [],
            serverTrackCount: nil,
            serverState: nil,
            availability: .available,
            sources: [.hints],
            refresh: .skipped,
        )
    }
}
