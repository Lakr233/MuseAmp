//
//  DatabaseManager.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

@preconcurrency import Combine
import Foundation
@preconcurrency import WCDBSwift

@globalActor
public actor DatabaseActor {
    public static let shared = DatabaseActor()
}

public enum DatabaseFormat {
    /// Version 2 adds the browse index (derived albums, artists, credits
    /// and keys). Builds before it rewrite the stamp to 1 when they open the
    /// file, which version 2 reads as "an older build wrote here".
    public static let indexSchemaVersion = 2
    public static let indexFormatVersion = 2
    /// The state database keeps its version 1 schema.
    public static let stateSchemaVersion = 1
    /// Version of the derived-data algorithm; bump it (with
    /// `LibraryIndexKey.algorithmVersion`) to compute every row again.
    public static let browseIndexVersion = LibraryIndexKey.algorithmVersion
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
    /// Server metadata stored for offline pages and search.
    public let catalogCache: CatalogMetadataCache

    private let initializationLock = NSLock()

    let dependencies: RuntimeDependencies
    let logger: DatabaseLogger
    let fileManager: LibraryFileManager
    let cacheCoordinator: CacheCoordinator
    let eventSubject: PassthroughSubject<LibraryEvent, Never>
    let changeCoalescer: LibraryChangeCoalescer

    /// Raw events, sent immediately and once per write, on the writer's
    /// thread.
    public nonisolated(unsafe) let events: AnyPublisher<LibraryEvent, Never>

    /// Coalesced change batches carrying the changed IDs, delivered in order
    /// on a private serial queue (see `LibraryChange`). Screens subscribe
    /// here and re-read only what a batch touches.
    public nonisolated(unsafe) let changes: AnyPublisher<LibraryChange, Never>

    var indexStore: IndexStore?
    var stateStore: StateStore?

    let browseStatus = BrowseIndexStatus()
    let maintenanceScheduler = BrowseMaintenanceScheduler()
    private let recoveryLock = NSLock()
    private var storedRecoveryReport = DatabaseRecoveryReport.clean
    /// Tests stop the background pass at a phase by throwing here.
    nonisolated(unsafe) var browseFaultHook: (@Sendable (BrowseMaintenancePhase) throws -> Void)?
    @DatabaseActor var browseMaintenanceTask: Task<Void, Error>?
    /// Rows per background batch; tests lower it to get several batches.
    nonisolated(unsafe) var browseBatchSize = 500
    /// Wait before the next try at a deferred index upgrade; doubles per
    /// failure, up to 30 minutes.
    nonisolated(unsafe) var browseRetryDelay: TimeInterval = 30

    /// What bootstrap had to repair. Read after `initialize()`.
    public var recoveryReport: DatabaseRecoveryReport {
        recoveryLock.lock()
        defer { recoveryLock.unlock() }
        return storedRecoveryReport
    }

    /// Progress of the browse index. Lists read the slower path, without
    /// sections, until it is `.ready`.
    public var browseIndexState: BrowseIndexState {
        browseStatus.state
    }

    /// `includesSongsInBackup` is the app's Include Songs in Backups
    /// setting; bootstrap applies it with the library folders (see
    /// `LibraryPaths.applyBackupExclusion(includingSongs:)`).
    public convenience init(
        baseDirectory: URL? = nil,
        includesSongsInBackup: Bool = false,
        dependencies: RuntimeDependencies,
        logSink: LogSink? = nil,
    ) {
        self.init(
            baseDirectory: baseDirectory,
            includesSongsInBackup: includesSongsInBackup,
            dependencies: dependencies,
            logSink: logSink,
            changeCoalescer: LibraryChangeCoalescer(),
        )
    }

    init(
        baseDirectory: URL?,
        includesSongsInBackup: Bool = false,
        dependencies: RuntimeDependencies,
        logSink: LogSink?,
        changeCoalescer coalescer: LibraryChangeCoalescer,
    ) {
        paths = LibraryPaths(baseDirectory: baseDirectory, includesSongsInBackup: includesSongsInBackup, logSink: logSink)
        let subject = PassthroughSubject<LibraryEvent, Never>()
        lyricsCacheStore = LyricsCacheStore(paths: paths, logSink: logSink) { trackIDs in
            subject.send(.lyricsCacheChanged(trackIDs: trackIDs))
            coalescer.record { $0.lyricsTrackIDs.formUnion(trackIDs) }
        }
        self.dependencies = dependencies
        logger = DatabaseLogger(sink: logSink)
        fileManager = LibraryFileManager(paths: paths, logger: logger)
        cacheCoordinator = CacheCoordinator(paths: paths, lyricsStore: lyricsCacheStore, logger: logger)
        eventSubject = subject
        events = subject.eraseToAnyPublisher()
        changeCoalescer = coalescer
        changes = coalescer.publisher
        let catalogLink = CatalogProtectionLink()
        catalogCache = Self.makeCatalogCache(paths: paths, logSink: logSink, link: catalogLink)
        catalogLink.manager = self
    }

    /// The kit's write counter: it grows with every committed write. Read it
    /// before a query and compare it with `LibraryChange.generation` to tell
    /// whether a result already reflects a batch.
    public var changeGeneration: UInt64 {
        changeCoalescer.currentGeneration
    }

    /// Runs `body` with change delivery held, so a loop of writes (import,
    /// sync) produces one batch at its end instead of one per write. Batches
    /// nest; delivery resumes when the outermost one returns, and is never
    /// held for more than 2 s at a time, so long loops still show progress.
    ///
    /// `body` runs in the caller's isolation (main actor included), so it may
    /// touch the caller's state and call its callbacks.
    public func withChangeBatch<T>(
        isolation _: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T,
    ) async rethrows -> T {
        changeCoalescer.beginBatch()
        defer { changeCoalescer.endBatch() }
        return try await body()
    }

    /// Runs a read on a detached task: never on the main thread, never on
    /// `DatabaseActor`. Use it for list queries a screen needs.
    public func read<T: Sendable>(
        priority: TaskPriority = .userInitiated,
        _ body: @escaping @Sendable (DatabaseManager) throws -> T,
    ) async throws -> T {
        try await Task.detached(priority: priority) { [self] in
            try body(self)
        }.value
    }

    func recordChange(_ mutate: (inout LibraryChange.Pending) -> Void) {
        changeCoalescer.record(mutate)
    }

    /// Delivers pending changes now (batch commands call it when they end),
    /// unless a change batch is open.
    func flushChanges() {
        changeCoalescer.flushAtCommandEnd()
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

        var report = DatabaseRecoveryReport.clean
        let indexStore = try openIndexStore(report: &report)
        if paths.isRestoreCheckPending {
            scheduleRestoreCheck(indexStore)
        }

        let stateStore: StateStore
        do {
            let stateFileExists = FileManager.default.fileExists(atPath: paths.stateDatabaseURL.path)
            logger.info("DatabaseManager", "state database path=\(paths.stateDatabaseURL.path) exists=\(stateFileExists)")
            let opened = try DatabaseRecovery.openStateStore(paths: paths, logger: logger)
            if opened.recovered {
                report = DatabaseRecoveryReport(
                    indexRecreated: report.indexRecreated,
                    stateRecovered: true,
                    stateRecoveryScore: opened.score,
                    indexUpgradeDeferred: report.indexUpgradeDeferred,
                )
            }
            let candidate = opened.store
            let oldVersion = try candidate.schemaVersion()
            logger.info("DatabaseManager", "state database opened schema=\(oldVersion.map(String.init) ?? "nil")")
            try candidate.migrateIfNeeded(from: oldVersion, to: DatabaseFormat.stateSchemaVersion)
            stateStore = candidate
        } catch {
            logger.critical("DatabaseManager", "state bootstrap failed error=\(error.localizedDescription)")
            throw error
        }

        recoveryLock.lock()
        storedRecoveryReport = report
        recoveryLock.unlock()
        logger.info("DatabaseManager", "bootstrap completed")
        return (indexStore, stateStore)
    }

    /// The databases came back from a backup, and the songs may not match
    /// them: a backup copies file by file, while downloads and imports run.
    /// The background pass (`maintainBrowseIndexIfNeeded()`) rebuilds the
    /// index from the song files once, as after damage: it drops the rows
    /// of songs whose file did not come back and adds songs that have no
    /// row, keeps every file, and leaves playlists alone.
    private func scheduleRestoreCheck(_ indexStore: IndexStore) {
        do {
            try indexStore.setMeta("1", for: BrowseIndexMeta.needsRebuildKey)
            paths.finishRestoreCheck()
            logger.info("DatabaseManager", "restored library, the index is checked against the song files in the background")
        } catch {
            logger.error("DatabaseManager", "restore check scheduling failed error=\(error.localizedDescription)")
        }
    }

    /// Opens and migrates the index. Damage sets the file aside and starts
    /// an empty index marked for a rebuild; any other failure of the
    /// version 2 upgrade keeps the file on the version 1 path, and the
    /// background pass tries again.
    private func openIndexStore(report: inout DatabaseRecoveryReport) throws -> IndexStore {
        let url = paths.indexDatabaseURL
        logger.info("DatabaseManager", "index database path=\(url.path) exists=\(FileManager.default.fileExists(atPath: url.path))")
        do {
            let store = try IndexStore(databaseURL: url, logger: logger, artworkFileExists: cacheCoordinator.hasArtwork)
            if store.browseEnabled {
                do {
                    let migration = try store.migrateBrowse()
                    logger.info("DatabaseManager", "index migrated stamp=\(migration.stampBefore.map(String.init) ?? "nil")->\(migration.stampAfter) maxSeen=\(migration.maxSeenBefore.map(String.init) ?? "nil") regressed=\(migration.regressed) steps=\(migration.stepsRun)")
                } catch {
                    if IndexStore.isDamage(error) || store.database.isAlreadyCorrupted() {
                        throw error
                    }
                    logger.error("DatabaseManager", "index upgrade deferred error=\(error.localizedDescription)")
                    store.disableBrowse()
                }
            }
            if !store.browseEnabled {
                report = DatabaseRecoveryReport(indexUpgradeDeferred: true)
            }
            loadBrowseStatus(from: store)
            return store
        } catch {
            let damaged = IndexStore.isDamage(error) || WCDBSwift.Database(at: url.path).isAlreadyCorrupted()
            guard damaged else {
                logger.critical("DatabaseManager", "index bootstrap failed error=\(error.localizedDescription)")
                throw error
            }
            logger.critical("DatabaseManager", "index database damaged, setting it aside error=\(error.localizedDescription)")
            let moved = try DatabaseRecovery.moveAside(url, paths: paths, logger: logger)
            let store = try IndexStore(databaseURL: url, logger: logger, artworkFileExists: cacheCoordinator.hasArtwork)
            _ = try store.migrate()
            DatabaseRecovery.salvageIndex(from: moved, into: store, logger: logger)
            try store.setMeta("1", for: BrowseIndexMeta.needsRebuildKey)
            try store.setSchemaVersions(schema: DatabaseFormat.indexSchemaVersion, format: DatabaseFormat.indexFormatVersion)
            report = DatabaseRecoveryReport(indexRecreated: true)
            loadBrowseStatus(from: store)
            return store
        }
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
