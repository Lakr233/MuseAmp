//
//  AppEnvironment.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import Foundation
import MuseAmpDatabaseKit

final class AppEnvironment {
    let paths: LibraryPaths
    let apiClient: APIClient
    let databaseManager: DatabaseManager
    let libraryDatabase: MusicLibraryDatabase
    let metadataReader: EmbeddedMetadataReader
    let lyricsCacheStore: LyricsCacheStore
    let networkMonitor: NetworkMonitor
    let playlistStore: PlaylistStore
    let downloadStore: DownloadStore
    let downloadManager: DownloadManager
    let playbackController: PlaybackController
    let playHistoryStore: PlayHistoryStore
    let lyricsService: LyricsService
    let lyricsReloadService: LyricsReloadService
    let audioFileImporter: AudioFileImporter
    let playlistCoverArtworkCache: PlaylistCoverArtworkCache
    let trackArtworkRepairService: TrackArtworkRepairService
    let screenAwakeCoordinator: ScreenAwakeCoordinator
    let searchSession: SearchSession

    private var cancellables: Set<AnyCancellable> = []

    convenience init(
        apiBaseURL: URL = AppPreferences.defaultAPIBaseURL,
        baseDirectory: URL? = nil,
    ) {
        do {
            let manager = try Self.initializeDatabaseManagerSynchronously(
                baseDirectory: baseDirectory,
            )
            self.init(databaseManager: manager, apiBaseURL: apiBaseURL)
        } catch {
            AppLog.error("AppEnvironment", "DatabaseManager bootstrap failed: \(error)")
            fatalError("DatabaseManager bootstrap failed: \(error)")
        }
    }

    init(
        databaseManager: DatabaseManager,
        apiBaseURL: URL = AppPreferences.defaultAPIBaseURL,
    ) {
        let paths = databaseManager.paths
        self.paths = paths
        self.databaseManager = databaseManager
        apiClient = APIClient(baseURL: apiBaseURL)
        Self.configureImagePipeline()

        metadataReader = EmbeddedMetadataReader()
        libraryDatabase = MusicLibraryDatabase(databaseManager: databaseManager, paths: paths)
        lyricsCacheStore = databaseManager.lyricsCacheStore
        playlistStore = PlaylistStore(database: libraryDatabase)
        downloadStore = DownloadStore(database: libraryDatabase, paths: paths)
        networkMonitor = NetworkMonitor()
        let screenAwakeCoordinator = ScreenAwakeCoordinator()
        self.screenAwakeCoordinator = screenAwakeCoordinator
        downloadManager = DownloadManager(
            paths: paths,
            databaseManager: databaseManager,
            downloadStore: downloadStore,
            apiClient: apiClient,
            lyricsCacheStore: databaseManager.lyricsCacheStore,
            networkMonitor: networkMonitor,
            screenAwakeHandler: { shouldKeepAwake in
                screenAwakeCoordinator.setActive(shouldKeepAwake, for: .downloadsActive)
            },
        )
        let playHistoryStore = PlayHistoryStore(fileURL: paths.playHistoryURL)
        self.playHistoryStore = playHistoryStore
        playbackController = PlaybackController(
            database: libraryDatabase,
            metadataReader: metadataReader,
            paths: paths,
            playlistStore: playlistStore,
            playHistoryStore: playHistoryStore,
        )
        lyricsService = LyricsService(
            apiClient: apiClient,
            lyricsCacheStore: databaseManager.lyricsCacheStore,
            database: libraryDatabase,
        )
        lyricsReloadService = LyricsReloadService(
            apiClient: apiClient,
            lyricsCacheStore: databaseManager.lyricsCacheStore,
            database: libraryDatabase,
        )
        playlistCoverArtworkCache = PlaylistCoverArtworkCache()
        audioFileImporter = AudioFileImporter(
            paths: paths,
            database: libraryDatabase,
            metadataReader: metadataReader,
        )
        trackArtworkRepairService = TrackArtworkRepairService(
            paths: paths,
            apiClient: apiClient,
        )
        searchSession = SearchSession(
            libraryDatabase: libraryDatabase,
            lyricsCacheStore: databaseManager.lyricsCacheStore,
            playlistStore: playlistStore,
            apiClient: apiClient,
        )

        refreshTrackTitleSanitizer()
        observeDatabaseEvents()
    }

    func makeSyncTransferSession() -> SyncTransferSession {
        SyncTransferSession(
            paths: paths,
            libraryDatabase: libraryDatabase,
            lyricsCacheStore: lyricsCacheStore,
            audioFileImporter: audioFileImporter,
            apiClient: apiClient,
        )
    }

    func refreshTrackTitleSanitizer() {
        do {
            try TrackTitleSanitizer.refresh(titles: libraryDatabase.allTracks().map(\.title))
        } catch {
            AppLog.error(self, "refreshTrackTitleSanitizer failed error=\(error)")
        }
    }

    private func observeDatabaseEvents() {
        databaseManager.events
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                self?.handleDatabaseEvent(event)
            }
            .store(in: &cancellables)
    }

    private func handleDatabaseEvent(_ event: LibraryEvent) {
        switch event {
        case .indexRebuildFinished, .tracksChanged:
            refreshTrackTitleSanitizer()
            NotificationCenter.default.post(name: .libraryDidSync, object: nil)
        case let .artworkCacheChanged(trackIDs):
            NotificationCenter.default.post(
                name: .artworkDidUpdate,
                object: nil,
                userInfo: [AppNotificationUserInfoKey.trackIDs: Array(trackIDs)],
            )
        default:
            break
        }
    }
}
