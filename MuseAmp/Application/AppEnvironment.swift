//
//  AppEnvironment.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import ConfigurableKit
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
    /// Offline versus unreachable, shared by album pages and search.
    let serverAvailability: ServerAvailabilityMonitor
    /// Every album page reads through it: library, stored data, server.
    let libraryResolver: LibraryResolver
    let playlistStore: PlaylistStore
    let downloadStore: DownloadStore
    let downloadManager: DownloadManager
    /// The Include Songs in Backups switch in Settings.
    let libraryBackupStore: LibraryBackupStore
    let playbackController: PlaybackController
    let playHistoryStore: PlayHistoryStore
    let lyricsService: LyricsService
    let lyricsReloadService: LyricsReloadService
    let audioFileImporter: AudioFileImporter
    let playlistCoverArtworkCache: PlaylistCoverArtworkCache
    let playlistCoverUpdateNotifier: PlaylistCoverUpdateNotifier
    let trackArtworkRepairService: TrackArtworkRepairService
    let screenAwakeCoordinator: ScreenAwakeCoordinator
    let searchEngine: LibrarySearchEngine
    let searchSession: SearchSession

    private var cancellables: Set<AnyCancellable> = []
    private var artworkCacheObserver: NSObjectProtocol?
    /// Serial, so title refreshes for consecutive batches never overlap.
    private let titleRefreshQueue = DispatchQueue(label: "wiki.qaq.MuseAmp.title-sanitizer-refresh", qos: .utility)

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
        let catalogClient = apiClient
        let serverAvailability = ServerAvailabilityMonitor(
            network: networkMonitor,
            hasConfiguredServer: { catalogClient.hasConfiguredServer },
        )
        self.serverAvailability = serverAvailability
        libraryResolver = LibraryResolver(
            database: databaseManager,
            catalog: databaseManager.catalogCache,
            apiClient: catalogClient,
            availability: serverAvailability,
        )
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
        libraryBackupStore = LibraryBackupStore(paths: paths)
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
        playlistCoverUpdateNotifier = PlaylistCoverUpdateNotifier(playlistStore: playlistStore)
        audioFileImporter = AudioFileImporter(
            paths: paths,
            database: libraryDatabase,
            metadataReader: metadataReader,
        )
        trackArtworkRepairService = TrackArtworkRepairService(
            paths: paths,
            apiClient: apiClient,
        )
        searchEngine = LibrarySearchEngine(source: DatabaseLibrarySearchSource(databaseManager: databaseManager))
        searchSession = SearchSession(
            engine: searchEngine,
            client: catalogClient,
            serverKey: { catalogClient.catalogServerKey },
            availability: serverAvailability,
            history: SearchHistoryStore(),
            catalogCache: CatalogMetadataSearchCache(cache: databaseManager.catalogCache, apiClient: apiClient),
            titleSettingChanges: ConfigurableKit.publisher(forKey: AppPreferences.cleanSongTitleKey, type: Bool.self)
                .dropFirst()
                .map { _ in () }
                .eraseToAnyPublisher(),
        )

        refreshTrackTitleSanitizer()
        observeLibraryChanges()
        artworkCacheObserver = observeArtworkCacheForBrowseIndex()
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

    /// Refreshes the title sanitizer from every stored title, synchronously.
    /// Runs once at launch; later refreshes follow library changes off the
    /// main thread.
    func refreshTrackTitleSanitizer() {
        Self.refreshTrackTitleSanitizer(using: databaseManager)
    }

    private nonisolated static func refreshTrackTitleSanitizer(using databaseManager: DatabaseManager) {
        do {
            try TrackTitleSanitizer.refresh(titles: databaseManager.allTrackTitles())
        } catch {
            AppLog.error("AppEnvironment", "refreshTrackTitleSanitizer failed error=\(error)")
        }
    }

    /// One notification per coalesced batch instead of one per write.
    private func observeLibraryChanges() {
        databaseManager.changes
            .receive(on: DispatchQueue.main)
            .sink { [weak self] change in
                self?.handleLibraryChange(change)
            }
            .store(in: &cancellables)
    }

    private func handleLibraryChange(_ change: LibraryChange) {
        // Every batch, playlists and lyrics included; the engine drops what
        // it has not indexed.
        searchEngine.handle(change)
        if !change.artworkTrackIDs.isEmpty {
            NotificationCenter.default.post(
                name: .artworkDidUpdate,
                object: nil,
                userInfo: [AppNotificationUserInfoKey.trackIDs: Array(change.artworkTrackIDs)],
            )
        }
        guard change.touchesTracks || change.isFullReload else {
            // Album or artist rows changed without a track (a new cover, a
            // credit parsed again): lists reload, titles stay.
            if !change.albumIDs.isEmpty || !change.artistKeys.isEmpty {
                NotificationCenter.default.post(
                    name: .libraryDidSync,
                    object: nil,
                    userInfo: [AppNotificationUserInfoKey.libraryChange: change],
                )
            }
            return
        }
        // Titles are refreshed before screens hear about the change, so a
        // reload already sanitizes new titles.
        let databaseManager = databaseManager
        titleRefreshQueue.async {
            Self.refreshTrackTitleSanitizer(using: databaseManager)
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: .libraryDidSync,
                    object: nil,
                    userInfo: [AppNotificationUserInfoKey.libraryChange: change],
                )
            }
        }
    }
}
