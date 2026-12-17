//
//  AppEnvironment+Bootstrap.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import Kingfisher
import MuseAmpDatabaseKit

extension AppEnvironment {
    /// Opens the journal in the default library at launch, so work that runs
    /// before the library boots is written to it instead of dropped.
    static func bootstrapLogging() {
        AppLog.bootstrap(with: LibraryPaths(includesSongsInBackup: AppPreferences.isSongsInBackupEnabled()))
    }

    static func initializeDatabaseManagerSynchronously(
        baseDirectory: URL? = nil,
    ) throws -> DatabaseManager {
        let manager = makeDatabaseManager(baseDirectory: baseDirectory)
        try manager.initializeSynchronously()
        return manager
    }

    /// The manager, not opened yet: `initialize()` opens the databases and
    /// runs any upgrade or recovery on the database actor.
    static func makeDatabaseManager(baseDirectory: URL? = nil) -> DatabaseManager {
        let paths = LibraryPaths(
            baseDirectory: baseDirectory,
            includesSongsInBackup: AppPreferences.isSongsInBackupEnabled(),
        )
        AppLog.bootstrap(with: paths)
        let metadataReader = EmbeddedMetadataReader()
        return DatabaseManager(
            baseDirectory: paths.baseDirectory,
            includesSongsInBackup: paths.includesSongsInBackup,
            dependencies: makeRuntimeDependencies(
                metadataReader: metadataReader,
                paths: paths,
            ),
            logSink: { level, scope, message in
                switch level {
                case .verbose:
                    AppLog.verbose(scope, message)
                case .info:
                    AppLog.info(scope, message)
                case .warning:
                    AppLog.warning(scope, message)
                case .error, .critical:
                    AppLog.error(scope, message)
                }
            },
        )
    }

    static func makeRuntimeDependencies(
        metadataReader: EmbeddedMetadataReader,
        paths: LibraryPaths,
    ) -> RuntimeDependencies {
        RuntimeDependencies(
            inspectAudioFile: { fileURL in
                let relativePath = paths.relativeAudioPath(for: fileURL)
                let pathParts = relativePath.split(separator: "/", maxSplits: 1).map(String.init)
                let albumID = pathParts.first
                let trackID = URL(fileURLWithPath: pathParts.last ?? fileURL.lastPathComponent)
                    .deletingPathExtension()
                    .lastPathComponent
                let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
                let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                let modifiedAt = attributes[.modificationDate] as? Date ?? .init()
                let record = try await metadataReader.makeTrackRecord(
                    fileURL: fileURL,
                    relativePath: relativePath,
                    trackID: trackID,
                    albumID: albumID,
                    fileSize: fileSize,
                    modifiedAt: modifiedAt,
                )
                let artwork = await metadataReader.extractArtwork(from: fileURL)
                let metadata = ImportedTrackMetadata(
                    trackID: record.trackID,
                    albumID: record.albumID,
                    title: record.title,
                    artistName: record.artistName,
                    albumTitle: record.albumTitle,
                    albumArtistName: record.albumArtistName,
                    durationSeconds: record.durationSeconds,
                    trackNumber: record.trackNumber,
                    discNumber: record.discNumber,
                    genreName: record.genreName,
                    composerName: record.composerName,
                    releaseDate: record.releaseDate,
                    lyrics: nil,
                    sourceKind: .unknown,
                )
                return AudioFileInspection(
                    metadata: metadata,
                    embeddedArtwork: artwork,
                )
            },
        )
    }

    /// Tracks indexed before album artist, track and disc numbers were read
    /// correctly from file tags have them missing, and a library refresh
    /// skips unchanged files. Fill them in once, in the background, by
    /// re-reading only those tags.
    func backfillTrackTagsIfNeeded() {
        let databaseManager = databaseManager
        let metadataReader = metadataReader
        Task(priority: .utility) {
            do {
                try await databaseManager.backfillTrackTagsIfNeeded { fileURL in
                    await metadataReader.trackTags(at: fileURL)
                }
            } catch {
                AppLog.error("AppEnvironment", "backfillTrackTagsIfNeeded failed error=\(error.localizedDescription)")
            }
        }
    }

    static func configureImagePipeline() {
        let cache = ImageCache.default
        cache.memoryStorage.config.totalCostLimit = 100 * 1024 * 1024
        cache.memoryStorage.config.countLimit = 512
        cache.diskStorage.config.sizeLimit = 500 * 1024 * 1024

        KingfisherManager.shared.defaultOptions += [.backgroundDecode]
    }
}

/// Boots the shared `AppEnvironment` once per process. The app window and
/// the CarPlay screen can each connect first, and either may connect alone,
/// so both ask this loader and receive the same environment.
@MainActor
final class AppEnvironmentLoader {
    private var loadTask: Task<AppEnvironment, any Error>?
    /// Restores the queue saved by the last session. Set together with
    /// `environment`.
    private var playbackRestoreTask: Task<Void, Never>?
    private let makeEnvironment: @MainActor () async throws -> AppEnvironment
    private let restorePlayback: @MainActor (AppEnvironment) async -> Void

    private(set) var environment: AppEnvironment?

    /// Tests pass their own environment and restore.
    init(
        makeEnvironment: @escaping @MainActor () async throws -> AppEnvironment = AppEnvironmentLoader.makeLaunchEnvironment,
        restorePlayback: @escaping @MainActor (AppEnvironment) async -> Void = AppEnvironmentLoader.restoreSavedPlayback(in:),
    ) {
        self.makeEnvironment = makeEnvironment
        self.restorePlayback = restorePlayback
    }

    func load() async throws -> AppEnvironment {
        if let environment {
            return environment
        }
        let task = loadTask ?? makeLoadTask()
        loadTask = task
        do {
            return try await task.value
        } catch {
            if loadTask == task {
                loadTask = nil
            }
            throw error
        }
    }

    /// The environment once the queue of the last session is restored.
    /// App Intents read or replace the queue, and launch restores it in
    /// the background: a queue an intent starts before the restore ends
    /// would be replaced by the old one, and the current song would read
    /// as nothing.
    func loadRestoringPlayback() async throws -> AppEnvironment {
        let environment = try await load()
        await playbackRestoreTask?.value
        return environment
    }

    private func makeLoadTask() -> Task<AppEnvironment, any Error> {
        Task { @MainActor [weak self, makeEnvironment, restorePlayback] in
            let environment = try await makeEnvironment()
            let restoreTask = Task { @MainActor [environment] in
                await restorePlayback(environment)
            }
            self?.environment = environment
            self?.playbackRestoreTask = restoreTask
            AppLog.info("AppEnvironmentLoader", "environment ready")
            Task { @MainActor [environment] in
                await restoreTask.value
                environment.downloadManager.reconcileOnLaunch()
                environment.backfillTrackTagsIfNeeded()
                environment.libraryDatabase.startBrowseIndexMaintenance()
            }
            return environment
        }
    }

    static func makeLaunchEnvironment() async throws -> AppEnvironment {
        let manager = AppEnvironment.makeDatabaseManager()
        // Opening, upgrading and any recovery run on the database actor,
        // off the main thread.
        try await manager.initialize()
        return AppEnvironment(databaseManager: manager)
    }

    static func restoreSavedPlayback(in environment: AppEnvironment) async {
        _ = await environment.playbackController.restorePersistedPlaybackIfNeeded()
    }
}
