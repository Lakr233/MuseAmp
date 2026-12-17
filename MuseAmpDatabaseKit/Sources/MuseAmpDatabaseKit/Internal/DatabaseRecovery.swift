//
//  DatabaseRecovery.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

/// Recovery for damaged database files. Only damage (SQLite "corrupt" or
/// "not a database", or WCDB's own corruption flag) leads here; any other
/// error keeps the file as it is.
enum DatabaseRecovery {
    static let recoveredDirectoryName = "Recovered"

    static func recoveredDirectory(paths: LibraryPaths) -> URL {
        paths.databaseDirectory.appendingPathComponent(recoveredDirectoryName, isDirectory: true)
    }

    /// The database file and every sidecar WCDB and SQLite keep next to it
    /// (`-wal`, `-shm`, backup material, …).
    static func databaseFiles(at url: URL) -> [URL] {
        let directory = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.lastPathComponent.hasPrefix(name) }
    }

    static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date()) + "-" + String(UUID().uuidString.prefix(8))
    }

    /// Closes the database at `url` and moves its files into `Recovered/`.
    /// Returns the moved main file.
    static func moveAside(_ url: URL, paths: LibraryPaths, logger: DatabaseLogger) throws -> URL {
        let target = try copyOrMove(url, paths: paths, logger: logger, move: true)
        logger.critical("DatabaseRecovery", "moved damaged database aside file=\(url.lastPathComponent) to=\(target.lastPathComponent)")
        return target
    }

    /// Copies the files of the database at `url` into `Recovered/` while it
    /// is closed. Returns the copied main file; throws when any file could
    /// not be copied, so nothing destructive runs without the copy.
    static func keepCopy(_ url: URL, paths: LibraryPaths, logger: DatabaseLogger) throws -> URL {
        try copyOrMove(url, paths: paths, logger: logger, move: false)
    }

    private static func copyOrMove(_ url: URL, paths: LibraryPaths, logger: DatabaseLogger, move: Bool) throws -> URL {
        let fileManager = FileManager.default
        let directory = recoveredDirectory(paths: paths)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Damaged copies stay on this device, even while the databases go
        // into backups.
        paths.excludeFromBackup(directory)
        let base = url.deletingPathExtension().lastPathComponent + "-" + timestamp()
        let mainTarget = directory.appendingPathComponent(base + "." + url.pathExtension, isDirectory: false)
        var failure: (any Error)?
        let database = WCDBSwift.Database(at: url.path)
        let operation = { () in
            for file in databaseFiles(at: url) {
                let suffix = String(file.lastPathComponent.dropFirst(url.lastPathComponent.count))
                let target = directory.appendingPathComponent(base + "." + url.pathExtension + suffix, isDirectory: false)
                do {
                    if move {
                        try fileManager.moveItem(at: file, to: target)
                    } else {
                        try fileManager.copyItem(at: file, to: target)
                    }
                } catch {
                    logger.error("DatabaseRecovery", "\(move ? "move" : "copy") failed file=\(file.lastPathComponent) error=\(error.localizedDescription)")
                    failure = failure ?? error
                }
            }
        }
        try database.close(onClosed: operation)
        if let failure {
            throw failure
        }
        return mainTarget
    }

    /// Reads dates added and source credits from a damaged index that was
    /// set aside, as far as it can still be read, into the new index.
    static func salvageIndex(from movedURL: URL, into store: IndexStore, logger: DatabaseLogger) {
        let damaged = WCDBSwift.Database(at: movedURL.path)
        defer { damaged.close() }
        var dates: [RecoveredTrackRow] = []
        do {
            let rows = try damaged.getRows(
                on: [TrackRow.Properties.trackID, TrackRow.Properties.createdAt],
                fromTable: TrackRow.tableName,
            )
            for row in rows where row.count == 2 {
                let trackID = row[0].stringValue
                let createdAt = row[1].doubleValue
                guard !trackID.isEmpty, createdAt > 0 else {
                    continue
                }
                dates.append(RecoveredTrackRow(trackID: trackID, createdAt: Date(timeIntervalSince1970: createdAt)))
            }
        } catch {
            logger.warning("DatabaseRecovery", "dates added could not be read from the damaged index error=\(error.localizedDescription)")
        }
        var credits: [TrackSourceCreditsRow] = []
        do {
            credits = try damaged.getObjects(fromTable: TrackSourceCreditsRow.tableName)
        } catch {
            logger.warning("DatabaseRecovery", "source credits could not be read from the damaged index error=\(error.localizedDescription)")
        }
        do {
            try store.database.run(transaction: { _ in
                if !dates.isEmpty {
                    try store.database.insertOrReplace(dates, intoTable: RecoveredTrackRow.tableName)
                }
                if !credits.isEmpty {
                    try store.database.insertOrReplace(credits, intoTable: TrackSourceCreditsRow.tableName)
                }
            })
            logger.info("DatabaseRecovery", "salvaged dates=\(dates.count) credits=\(credits.count)")
        } catch {
            logger.error("DatabaseRecovery", "salvage write failed error=\(error.localizedDescription)")
        }
    }

    // MARK: - State database

    /// Marker written when WCDB reports corruption while the app runs; the
    /// next launch checks the file before using it.
    static func stateCorruptionMarker(paths: LibraryPaths) -> URL {
        paths.databaseDirectory.appendingPathComponent("library_state.corrupted", isDirectory: false)
    }

    struct StateOpenResult {
        let store: StateStore
        let recovered: Bool
        let score: Double
    }

    /// Opens the state database. When it is damaged (open failure, or a
    /// corruption reported during the last run and confirmed by a full
    /// check), keeps a copy in `Recovered/`, retrieves what WCDB can, and
    /// starts empty only when retrieval fails. Deposited backup material is
    /// never removed automatically.
    static func openStateStore(paths: LibraryPaths, logger: DatabaseLogger) throws -> StateOpenResult {
        let url = paths.stateDatabaseURL
        let marker = stateCorruptionMarker(paths: paths)
        let reportedCorrupt = FileManager.default.fileExists(atPath: marker.path)
        do {
            let store = try StateStore(databaseURL: url, corruptionMarker: marker)
            guard reportedCorrupt else {
                return StateOpenResult(store: store, recovered: false, score: 1)
            }
            try? FileManager.default.removeItem(at: marker)
            guard !store.isIntact() else {
                logger.info("DatabaseRecovery", "state database reported corrupt last run, full check passed")
                return StateOpenResult(store: store, recovered: false, score: 1)
            }
            logger.critical("DatabaseRecovery", "state database failed the full check, retrieving")
        } catch {
            let database = WCDBSwift.Database(at: url.path)
            guard IndexStore.isDamage(error) || database.isAlreadyCorrupted() else {
                throw error
            }
            logger.critical("DatabaseRecovery", "state database damaged error=\(error.localizedDescription)")
        }
        try? FileManager.default.removeItem(at: marker)
        return try retrieveState(url: url, marker: marker, paths: paths, logger: logger)
    }

    private static func retrieveState(url: URL, marker: URL, paths: LibraryPaths, logger: DatabaseLogger) throws -> StateOpenResult {
        // Retrieval rewrites the file and an empty start deletes it: without
        // a copy, leave the file alone and fail the launch, as before
        // recovery existed. The next launch tries again.
        let kept = try keepCopy(url, paths: paths, logger: logger)
        logger.info("DatabaseRecovery", "kept a copy of the damaged state database as \(kept.lastPathComponent)")
        let database = WCDBSwift.Database(at: url.path)
        do {
            let score = try database.retrieve(with: nil)
            let store = try StateStore(databaseURL: url, corruptionMarker: marker)
            logger.critical("DatabaseRecovery", "state database retrieved score=\(score)")
            return StateOpenResult(store: store, recovered: true, score: score)
        } catch {
            logger.critical("DatabaseRecovery", "state retrieval failed, starting empty error=\(error.localizedDescription)")
        }
        try database.close {
            for file in databaseFiles(at: url) where !file.lastPathComponent.contains(".material") && !file.lastPathComponent.hasSuffix(".factory") {
                try? FileManager.default.removeItem(at: file)
            }
        }
        let store = try StateStore(databaseURL: url, corruptionMarker: marker)
        return StateOpenResult(store: store, recovered: true, score: 0)
    }
}
