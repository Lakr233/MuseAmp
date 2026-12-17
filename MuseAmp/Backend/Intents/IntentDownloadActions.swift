//
//  IntentDownloadActions.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

/// What the download App Intents do: queue the songs of a playlist or an
/// album that are not on this device, with the requests the pages build
/// (`SongDownloadRequests`), into the download manager the Downloads page
/// shows. The manager keeps its network rules: on cellular, songs wait
/// for Wi-Fi unless allowed there from Downloads.
@MainActor
struct IntentDownloadActions {
    /// What was queued, and whether the downloads start now.
    nonisolated enum Outcome: Equatable {
        case started(count: Int)
        /// On cellular the manager holds new downloads until Wi-Fi.
        case waitingForWiFi(count: Int)
    }

    /// How long to wait for the system's first network report on a cold
    /// launch before queueing anyway.
    nonisolated static let defaultNetworkReportWait: Duration = .seconds(1)

    let playlistStore: PlaylistStore
    let downloadManager: DownloadManager
    let apiClient: APIClient
    let albums: any AlbumUpdatesProviding
    let networkReportWait: Duration

    init(
        playlistStore: PlaylistStore,
        downloadManager: DownloadManager,
        apiClient: APIClient,
        albums: any AlbumUpdatesProviding,
        networkReportWait: Duration = Self.defaultNetworkReportWait,
    ) {
        self.playlistStore = playlistStore
        self.downloadManager = downloadManager
        self.apiClient = apiClient
        self.albums = albums
        self.networkReportWait = networkReportWait
    }

    init(environment: AppEnvironment) {
        self.init(
            playlistStore: environment.playlistStore,
            downloadManager: environment.downloadManager,
            apiClient: environment.apiClient,
            albums: environment.libraryResolver,
        )
    }

    /// The shared environment; downloads do not read the saved queue.
    static func load() async throws -> IntentDownloadActions {
        try await IntentDownloadActions(environment: AppDelegate.environmentLoader.load())
    }

    private var networkMonitor: NetworkMonitor {
        downloadManager.networkMonitor
    }

    /// The playlist's songs that are not downloaded or queued yet, like
    /// Download All on the playlist page.
    func downloadPlaylist(id: UUID) async throws -> Outcome {
        guard let playlist = playlistStore.playlist(for: id) else {
            throw IntentFailure.playlistNotFound
        }
        guard !playlist.songs.isEmpty else {
            throw IntentFailure.emptyPlaylist
        }
        // Known from the device alone, so it is said even offline, and the
        // server is not asked about songs already here.
        let missing = playlist.songs.filter { downloadManager.wouldQueue(trackID: $0.trackID) }
        guard !missing.isEmpty else {
            throw IntentFailure.nothingToDownload
        }
        let connection = try await requireNetwork()
        let requests = await SongDownloadRequests.playlist(missing, apiClient: apiClient)
        return try submit(requests, connection: connection, logContext: "playlistID=\(id)")
    }

    /// The album's songs that are not downloaded or queued yet, like Save
    /// to Library on the album page. The server lists the album, so this
    /// needs it, unless a stored server answer already shows every song
    /// downloaded or downloading.
    func downloadAlbum(id: String) async throws -> Outcome {
        let reference = AlbumReference(albumID: id)
        // Said even offline, as for a playlist.
        let stored = await albums.storedAlbum(for: reference)
        if hasEverySong(of: stored) {
            throw IntentFailure.nothingToDownload
        }
        let connection = try await requireNetwork()
        var latest: ResolvedAlbum?
        for await update in albums.albumUpdates(for: reference, refresh: .ifStale) {
            latest = update
        }
        guard let album = latest, !album.tracks.isEmpty else {
            throw IntentFailure.albumNotFound
        }
        let requests = SongDownloadRequests.album(album, apiClient: apiClient)
            .filter { downloadManager.wouldQueue(trackID: $0.trackID) }
        guard !requests.isEmpty else {
            // Without the server's list the library rows may not be all.
            if case let .failed(availability) = album.refresh {
                throw Self.failure(for: availability)
            }
            throw IntentFailure.nothingToDownload
        }
        return try submit(requests, connection: connection, logContext: "albumID=\(id)")
    }

    /// The server's whole track list is known (a stored answer that lists
    /// as many songs as it counts) and none of them would be queued. The
    /// library's rows alone may not be the whole album.
    private func hasEverySong(of album: ResolvedAlbum) -> Bool {
        guard album.serverState == .present,
              let count = album.serverTrackCount, count > 0,
              album.tracks.count >= count
        else {
            return false
        }
        return album.tracks.allSatisfy { !downloadManager.wouldQueue(trackID: $0.songID) }
    }

    // MARK: - Network

    /// The connection to queue on: a server must be set up and the system
    /// must not report the device offline. Nil when the system has not
    /// reported yet; the manager starts the songs once it does.
    private func requireNetwork() async throws -> NetworkMonitor.ConnectionType? {
        guard apiClient.hasConfiguredServer else {
            throw IntentFailure.serverNotConfigured
        }
        if !networkMonitor.hasReported {
            let deadline = ContinuousClock.now + networkReportWait
            while !networkMonitor.hasReported, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard networkMonitor.hasReported else {
            return nil
        }
        let connection = networkMonitor.connectionType
        guard connection != .none else {
            throw IntentFailure.offline
        }
        return connection
    }

    private func submit(
        _ requests: [SongDownloadRequest],
        connection: NetworkMonitor.ConnectionType?,
        logContext: String,
    ) throws -> Outcome {
        let result = downloadManager.submitRequests(requests)
        AppLog.info(
            "IntentDownloadActions",
            "submit queued=\(result.queued) skipped=\(result.skipped) connection=\(String(describing: connection)) \(logContext)",
        )
        guard result.queued > 0 else {
            throw IntentFailure.nothingToDownload
        }
        return connection == .cellular ? .waitingForWiFi(count: result.queued) : .started(count: result.queued)
    }

    private static func failure(for availability: CatalogAvailability) -> IntentFailure {
        switch availability {
        case .notConfigured:
            .serverNotConfigured
        case .offline:
            .offline
        case .unknown, .unreachable, .available:
            .serverUnreachable
        }
    }
}
