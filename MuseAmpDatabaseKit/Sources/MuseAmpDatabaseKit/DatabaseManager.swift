//
//  DatabaseManager.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

@preconcurrency import Combine
import Foundation

@globalActor
public actor DatabaseActor {
    public static let shared = DatabaseActor()
}

public enum DatabaseFormat {
    public static let indexSchemaVersion = 1
    public static let indexFormatVersion = 1
    public static let stateSchemaVersion = 1
}

public struct AudioFileInspection: Sendable {
    public let metadata: ImportedTrackMetadata
    public let embeddedArtwork: Data?

    public init(metadata: ImportedTrackMetadata, embeddedArtwork: Data?) {
        self.metadata = metadata
        self.embeddedArtwork = embeddedArtwork
    }
}

public struct RuntimeDependencies: Sendable {
    public let inspectAudioFile: @Sendable (URL) async throws -> AudioFileInspection

    public init(
        inspectAudioFile: @escaping @Sendable (URL) async throws -> AudioFileInspection,
    ) {
        self.inspectAudioFile = inspectAudioFile
    }
}

public final class DatabaseManager: @unchecked Sendable {
    public let paths: LibraryPaths
    public let lyricsCacheStore: LyricsCacheStore

    private let initializationLock = NSLock()

    let dependencies: RuntimeDependencies
    let logger: DatabaseLogger
    let fileManager: LibraryFileManager
    let cacheCoordinator: CacheCoordinator
    let eventSubject: PassthroughSubject<LibraryEvent, Never>

    public nonisolated(unsafe) let events: AnyPublisher<LibraryEvent, Never>

    var indexStore: IndexStore?
    var stateStore: StateStore?

    public init(baseDirectory: URL? = nil, dependencies: RuntimeDependencies, logSink: LogSink? = nil) {
        paths = LibraryPaths(baseDirectory: baseDirectory, logSink: logSink)
        lyricsCacheStore = LyricsCacheStore(paths: paths, logSink: logSink)
        self.dependencies = dependencies
        logger = DatabaseLogger(sink: logSink)
        fileManager = LibraryFileManager(paths: paths, logger: logger)
        cacheCoordinator = CacheCoordinator(paths: paths, lyricsStore: lyricsCacheStore, logger: logger)
        let subject = PassthroughSubject<LibraryEvent, Never>()
        eventSubject = subject
        events = subject.eraseToAnyPublisher()
    }

    @DatabaseActor
    public func initialize() async throws {
        try initializeSynchronously()
    }

    public func initializeSynchronously() throws {
        initializationLock.lock()
        defer { initializationLock.unlock() }

        precondition(indexStore == nil, "DatabaseManager.initialize() must only be called once")
        let stores = try bootstrap()
        indexStore = stores.indexStore
        stateStore = stores.stateStore
    }

    func requireIndexStore() throws -> IndexStore {
        guard let indexStore else {
            throw notInitializedError()
        }
        return indexStore
    }

    func requireStateStore() throws -> StateStore {
        guard let stateStore else {
            throw notInitializedError()
        }
        return stateStore
    }

    func libraryScanner() throws -> LibraryScanner {
        try LibraryScanner(
            paths: paths,
            indexStore: requireIndexStore(),
            cacheCoordinator: cacheCoordinator,
            fileManager: fileManager,
            dependencies: dependencies,
            logger: logger,
        )
    }

    private func bootstrap() throws -> (indexStore: IndexStore, stateStore: StateStore) {
        logger.info("DatabaseManager", "bootstrap started baseDirectory=\(paths.baseDirectory.path)")
        try paths.ensureDirectoriesExist()

        let indexStore: IndexStore
        do {
            let indexFileExists = FileManager.default.fileExists(atPath: paths.indexDatabaseURL.path)
            logger.info("DatabaseManager", "index database path=\(paths.indexDatabaseURL.path) exists=\(indexFileExists)")
            let candidate = try IndexStore(databaseURL: paths.indexDatabaseURL, logger: logger)
            let oldSchema = try candidate.schemaVersion()
            let oldFormat = try candidate.formatVersion()
            let trackCount = (try? candidate.allTracks().count) ?? -1
            logger.info("DatabaseManager", "index database opened schema=\(oldSchema.map(String.init) ?? "nil") format=\(oldFormat.map(String.init) ?? "nil") tracks=\(trackCount)")
            if oldSchema != DatabaseFormat.indexSchemaVersion || oldFormat != DatabaseFormat.indexFormatVersion {
                logger.info("DatabaseManager", "index schema stamp needed expected=\(DatabaseFormat.indexSchemaVersion)/\(DatabaseFormat.indexFormatVersion)")
                try candidate.setSchemaVersions(
                    schema: DatabaseFormat.indexSchemaVersion,
                    format: DatabaseFormat.indexFormatVersion,
                )
            }
            indexStore = candidate
        } catch {
            logger.critical("DatabaseManager", "index bootstrap failed error=\(error.localizedDescription)")
            throw error
        }

        let stateStore: StateStore
        do {
            let stateFileExists = FileManager.default.fileExists(atPath: paths.stateDatabaseURL.path)
            logger.info("DatabaseManager", "state database path=\(paths.stateDatabaseURL.path) exists=\(stateFileExists)")
            let candidate = try StateStore(databaseURL: paths.stateDatabaseURL)
            let oldVersion = try candidate.schemaVersion()
            logger.info("DatabaseManager", "state database opened schema=\(oldVersion.map(String.init) ?? "nil")")
            try candidate.migrateIfNeeded(from: oldVersion, to: DatabaseFormat.stateSchemaVersion)
            stateStore = candidate
        } catch {
            logger.critical("DatabaseManager", "state bootstrap failed error=\(error.localizedDescription)")
            throw error
        }

        logger.info("DatabaseManager", "bootstrap completed")
        return (indexStore, stateStore)
    }

    private func notInitializedError() -> NSError {
        NSError(
            domain: "DatabaseManager",
            code: 0,
            userInfo: [
                NSLocalizedDescriptionKey: String(
                    localized: "DatabaseManager is not initialized",
                    bundle: .module,
                ),
            ],
        )
    }
}
