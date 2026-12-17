//
//  LibraryPaths.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

public struct LibraryPaths: Sendable {
    static let artworkCacheFileExtension = "jpg"
    static let lyricsCacheFileExtension = "lrc"

    public let baseDirectory: URL
    /// Whether `ensureDirectoriesExist()` lets the songs, with the library
    /// database that lists them, into iCloud and computer backups (Time
    /// Machine on a Mac). The app passes its Include Songs in Backups
    /// setting at launch; `applyBackupExclusion(includingSongs:)` follows a
    /// change while it runs.
    public let includesSongsInBackup: Bool
    private let cacheRootDirectory: URL
    private let logger: DatabaseLogger

    public var audioDirectory: URL {
        baseDirectory.appendingPathComponent("Audio", isDirectory: true)
    }

    public var incomingDirectory: URL {
        baseDirectory.appendingPathComponent("Incoming", isDirectory: true)
    }

    public var databaseDirectory: URL {
        baseDirectory.appendingPathComponent("Database", isDirectory: true)
    }

    public var logsDirectory: URL {
        baseDirectory.appendingPathComponent("Logs", isDirectory: true)
    }

    public var indexDatabaseURL: URL {
        databaseDirectory.appendingPathComponent("library_index.sqlite", isDirectory: false)
    }

    public var stateDatabaseURL: URL {
        databaseDirectory.appendingPathComponent("library_state.sqlite", isDirectory: false)
    }

    /// Stored server metadata (`CatalogMetadataCache`). Next to the library
    /// databases, not in Caches, which iOS may purge: offline pages depend on
    /// it. Excluded from backup with the rest of the library databases.
    public var catalogCacheDatabaseURL: URL {
        databaseDirectory.appendingPathComponent("catalog_cache.sqlite", isDirectory: false)
    }

    public var artworkCacheDirectory: URL {
        cacheRootDirectory.appendingPathComponent("LibraryArtwork", isDirectory: true)
    }

    public var lyricsCacheDirectory: URL {
        baseDirectory.appendingPathComponent("LibraryLyrics", isDirectory: true)
    }

    public var playbackStateURL: URL {
        baseDirectory.appendingPathComponent("playback-state.json", isDirectory: false)
    }

    public var playHistoryURL: URL {
        baseDirectory.appendingPathComponent("play-history.json", isDirectory: false)
    }

    /// What goes into backups while songs are included: the databases that
    /// list the songs and hold the playlists, then the songs. Songs restored
    /// without their databases would not show, so the databases go in first.
    public var songBackupDirectories: [URL] {
        [databaseDirectory, audioDirectory]
    }

    public init(baseDirectory: URL? = nil, includesSongsInBackup: Bool = false, logSink: LogSink? = nil) {
        logger = DatabaseLogger(sink: logSink)
        self.includesSongsInBackup = includesSongsInBackup
        if let baseDirectory {
            self.baseDirectory = baseDirectory
            cacheRootDirectory = baseDirectory.appendingPathComponent("Caches", isDirectory: true)
        } else {
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.baseDirectory = documents.appendingPathComponent("OfflineLibrary", isDirectory: true)
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            cacheRootDirectory = caches.appendingPathComponent("OfflineLibrary", isDirectory: true)
            Self.migrateFromApplicationSupportIfNeeded(to: self.baseDirectory, logger: logger)
        }
    }

    public func artworkCacheURL(for trackID: String) -> URL {
        artworkCacheDirectory.appendingPathComponent(
            "\(sanitizePathComponent(trackID)).\(Self.artworkCacheFileExtension)",
            isDirectory: false,
        )
    }

    public func lyricsCacheURL(for trackID: String) -> URL {
        lyricsCacheDirectory.appendingPathComponent(
            "\(sanitizePathComponent(trackID)).\(Self.lyricsCacheFileExtension)",
            isDirectory: false,
        )
    }

    public func absoluteAudioURL(for relativePath: String) -> URL {
        audioDirectory.appendingPathComponent(relativePath, isDirectory: false)
    }

    public func relativeAudioPath(for fileURL: URL) -> String {
        let audioRoot = audioDirectory.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        guard filePath.hasPrefix(audioRoot) else {
            return fileURL.lastPathComponent
        }

        let suffix = filePath.dropFirst(audioRoot.count)
        return suffix.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    public func inferredRelativePath(for trackID: String, albumID: String = "unknown", fileExtension: String = "m4a") -> String {
        let folder = sanitizePathComponent(albumID)
        let file = sanitizePathComponent(trackID) + "." + sanitizePathComponent(fileExtension)
        return "\(folder)/\(file)"
    }

    public func ensureDirectoriesExist() throws {
        migrateLegacyCacheDirectoriesIfNeeded()
        // Read before anything is created or flagged.
        let restoreCheck = restoreCheckForUnmarkedLibrary()
        let directories = [
            baseDirectory,
            audioDirectory,
            incomingDirectory,
            databaseDirectory,
            logsDirectory,
            artworkCacheDirectory,
            lyricsCacheDirectory,
        ]

        for directory in directories {
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: nil,
                )
            } catch {
                logger.error("LibraryPaths", "createDirectory failed path=\(directory.path) error=\(error.localizedDescription)")
                throw error
            }
        }

        applyBackupExclusion(includingSongs: includesSongsInBackup)
        // After the flags: the marker never goes into a backup.
        if let restoreCheck {
            writeRestoreCheck(restoreCheck)
        }
    }

    /// Keeps the library out of backups, except the songs and their
    /// databases (`songBackupDirectories`) when `includingSongs`. Returns
    /// whether every flag was written and reads back as written; when one
    /// was not, the library is kept out at least as far as before, and a
    /// later call tries again.
    ///
    /// Every change of the flags in the process goes through one serial
    /// path (`backupFlagQueue`), from any thread: never two at once, and a
    /// change asked for while an older one still waits replaces it, so the
    /// flags end as asked for last. A replaced change returns `true`: the
    /// newer one reports.
    ///
    /// The flag sits on each item of the library folder, not on the folder:
    /// a flag on a folder covers everything inside it. Builds before this
    /// one flagged the folder. Every item that stays out is flagged before
    /// that flag is cleared, so nothing that was kept out goes in, even for
    /// a moment; when an item cannot be flagged, the folder keeps its flag
    /// and the whole library stays out, as before. Damaged database copies
    /// in `Database/Recovered/` stay out while the databases go in.
    ///
    /// The songs never go in without the databases that list them: the
    /// databases go in first and the songs after them, and the songs go out
    /// first. When either cannot go in, both stay out.
    ///
    /// Each flag is read back from a new URL with no cached values; one
    /// that does not read back as written counts as not written. The system
    /// may write an earlier value of a flag again a moment after a newer one
    /// (seen on a Mac, milliseconds after the call), so a flag that reads
    /// otherwise is read again for up to `backupFlagSettleTime`; and as
    /// such a write can also come after the flag read back, and leave the
    /// earlier value, the flags of a change that held are read again a
    /// second and three seconds later (`backupFlagCheckDelays`), unless a
    /// newer change was asked for by then, and written again if one does
    /// not read as written. An item that is gone by the time its flag is
    /// written needs none. Items added to the library folder later are
    /// flagged by the next call (the app calls it at launch, and when it
    /// goes to the background or comes back).
    @discardableResult
    public func applyBackupExclusion(includingSongs: Bool) -> Bool {
        applyBackupExclusion(includingSongs: includingSongs, writeFlag: Self.writeBackupFlag, checksLater: true)
    }

    /// `writeFlag` writes one flag and `readFlag` reads one back (tests make
    /// them fail); `afterEachChange` runs after each write, with its item,
    /// so tests can read the flags. `checksLater` reads the flags again
    /// after `backupFlagCheckDelays`, from the file system.
    func applyBackupExclusion(
        includingSongs: Bool,
        writeFlag: (_ isExcluded: Bool, _ url: URL) throws -> Void,
        readFlag: (_ url: URL) throws -> Bool = LibraryPaths.readBackupFlag,
        checksLater: Bool = false,
        afterEachChange: (URL) -> Void = { _ in },
    ) -> Bool {
        let outcome = Self.backupFlagQueue.change(library: backupFlagLibraryKey) { request in
            let applied = writeBackupExclusion(
                includingSongs: includingSongs,
                writeFlag: writeFlag,
                readFlag: readFlag,
                afterEachChange: afterEachChange,
            )
            if applied, checksLater {
                checkBackupFlagsLater(includingSongs: includingSongs, request: request)
            }
            return applied
        }
        switch outcome {
        case let .done(applied):
            return applied
        case .superseded:
            logger.info("LibraryPaths", "applyBackupExclusion includingSongs=\(includingSongs) replaced by a newer change")
            return true
        }
    }

    /// Keeps one item out of backups, wherever it is, in turn with the
    /// changes of the library's flags. Returns whether the flag was written
    /// and holds (or the item is gone).
    @discardableResult
    func excludeFromBackup(_ url: URL) -> Bool {
        Self.backupFlagQueue.inTurn {
            do {
                try Self.writeBackupFlag(true, at: url)
                let readBack = try Self.readsBack(true, at: url, readFlag: Self.readBackupFlag)
                if !readBack {
                    logger.error("LibraryPaths", "excludeFromBackup did not hold path=\(url.lastPathComponent)")
                }
                return readBack
            } catch where Self.isMissingItem(error, at: url) {
                return true
            } catch {
                logger.error("LibraryPaths", "excludeFromBackup failed path=\(url.path) error=\(error.localizedDescription)")
                return false
            }
        }
    }

    /// Items' backup flags as backups see them, read afresh, all in one
    /// turn between the changes of the flags; `nil` for one that cannot be
    /// read. An item in a flagged folder may read as flagged too.
    public static func backupFlags(of urls: [URL]) -> [Bool?] {
        backupFlagQueue.inTurn {
            urls.map { try? readBackupFlag(at: $0) }
        }
    }

    static func writeBackupFlag(_ isExcluded: Bool, at url: URL) throws {
        var mutableURL = url
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = isExcluded
        try mutableURL.setResourceValues(resourceValues)
    }

    /// Reads a flag from a new URL with no cached values, so the answer
    /// comes from the file system and not from an earlier read or write.
    static func readBackupFlag(at url: URL) throws -> Bool {
        var fresh = URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)
        fresh.removeAllCachedResourceValues()
        return try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
    }

    /// Whether the flag of `url` reads as `expected`, read again every
    /// 10 ms for up to `backupFlagSettleTime` while it does not: the system
    /// may still be writing an earlier value.
    static func readsBack(_ expected: Bool, at url: URL, readFlag: (_ url: URL) throws -> Bool) throws -> Bool {
        let deadline = Date().addingTimeInterval(backupFlagSettleTime)
        while try readFlag(url) != expected {
            guard Date() < deadline else {
                return false
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return true
    }

    /// Whether a flag could not be written because the item is gone.
    static func isMissingItem(_ error: any Error, at url: URL) -> Bool {
        isNoSuchFile(error) || !FileManager.default.fileExists(atPath: url.path)
    }

    private static func isNoSuchFile(_ error: any Error) -> Bool {
        let error = error as NSError
        switch error.domain {
        case NSCocoaErrorDomain where error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError:
            return true
        case NSPOSIXErrorDomain where error.code == Int(ENOENT):
            return true
        default:
            guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError else {
                return false
            }
            return isNoSuchFile(underlying)
        }
    }

    // MARK: - Backup flags

    /// The serial path of every change of a library's backup flags.
    static let backupFlagQueue = LibraryBackupFlagQueue()

    /// How long a flag that reads back otherwise is read again before it
    /// counts as not written. On a Mac the system writes each flag again a
    /// few milliseconds after the call, earlier values first.
    static let backupFlagSettleTime: TimeInterval = 0.5

    /// The waits before each reading of a change's flags, from the change
    /// and then from the reading before; and how many times they are
    /// written again when one does not read as written.
    static let backupFlagCheckDelays: [TimeInterval] = [1, 2]
    static let backupFlagRewriteLimit = 3

    /// The library in `backupFlagQueue`: the same folder from any
    /// `LibraryPaths` value.
    var backupFlagLibraryKey: String {
        baseDirectory.standardizedFileURL.path
    }

    /// One change of the flags, run in turn by `applyBackupExclusion`.
    private func writeBackupExclusion(
        includingSongs: Bool,
        writeFlag: (_ isExcluded: Bool, _ url: URL) throws -> Void,
        readFlag: (_ url: URL) throws -> Bool,
        afterEachChange: (URL) -> Void,
    ) -> Bool {
        /// `readBack`: whether the flag must read back as written. The
        /// library folder's own clear is not read back: on a Mac an item
        /// reads as flagged under a flagged parent, and a clear that did not
        /// hold there shows on the songs and databases, which are read back.
        func setExcluded(_ isExcluded: Bool, _ url: URL, readBack: Bool = true) -> Bool {
            defer { afterEachChange(url) }
            do {
                try writeFlag(isExcluded, url)
                guard readBack else {
                    return true
                }
                guard try Self.readsBack(isExcluded, at: url, readFlag: readFlag) else {
                    logger.error("LibraryPaths", "setExcludedFromBackup did not hold path=\(url.lastPathComponent) excluded=\(isExcluded)")
                    return false
                }
                return true
            } catch where Self.isMissingItem(error, at: url) {
                logger.info("LibraryPaths", "setExcludedFromBackup skipped a missing item path=\(url.lastPathComponent)")
                return true
            } catch {
                logger.error("LibraryPaths", "setExcludedFromBackup failed path=\(url.path) excluded=\(isExcluded) error=\(error.localizedDescription)")
                return false
            }
        }

        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil)
        } catch {
            logger.error("LibraryPaths", "applyBackupExclusion list failed path=\(baseDirectory.path) error=\(error.localizedDescription)")
            _ = setExcluded(true, baseDirectory)
            return false
        }
        let songItems = includingSongs ? songBackupDirectories : []
        let songNames = Set(songItems.map(\.lastPathComponent))
        let recovered = DatabaseRecovery.recoveredDirectory(paths: self)
        // The songs go out before their databases, and both before the rest.
        let outOrder = songBackupDirectories.reversed().map(\.lastPathComponent)
        func outRank(_ url: URL) -> Int {
            outOrder.firstIndex(of: url.lastPathComponent) ?? outOrder.count
        }
        var excluded = items.filter { !songNames.contains($0.lastPathComponent) }
        excluded.sort { outRank($0) < outRank($1) }
        if FileManager.default.fileExists(atPath: recovered.path) {
            excluded.append(recovered)
        }

        var everyItemFlagged = true
        for item in excluded {
            everyItemFlagged = setExcluded(true, item) && everyItemFlagged
        }
        guard everyItemFlagged else {
            _ = setExcluded(true, baseDirectory)
            logger.error("LibraryPaths", "applyBackupExclusion kept the whole library out of backups, an item could not be flagged")
            return false
        }
        guard setExcluded(false, baseDirectory, readBack: false) else {
            logger.error("LibraryPaths", "applyBackupExclusion kept the whole library out of backups, the library folder kept its flag")
            return false
        }
        for item in songItems {
            guard setExcluded(false, item) else {
                var bothOut = true
                for song in songItems.reversed() {
                    bothOut = setExcluded(true, song) && bothOut
                }
                if !bothOut {
                    _ = setExcluded(true, baseDirectory)
                }
                logger.error("LibraryPaths", "applyBackupExclusion kept the songs and their databases out of backups, \(item.lastPathComponent) could not go in")
                return false
            }
        }
        logger.info("LibraryPaths", "applyBackupExclusion includingSongs=\(includingSongs) excluded=\(excluded.count) included=\(songItems.count)")
        return true
    }

    /// Reads the flags of a change again after each of
    /// `backupFlagCheckDelays`, unless a newer change was asked for by then,
    /// and writes them again when one does not read as written, then reads
    /// them again from the first delay. After `backupFlagRewriteLimit`
    /// rewrites the songs and their databases stay out until the next
    /// change (the app makes one when it comes back to the foreground). A
    /// library folder that is gone, or flagged as a whole, which keeps
    /// everything out, is left until the next change.
    private func checkBackupFlagsLater(includingSongs: Bool, request: UInt64, check: Int = 0, rewrites: Int = 0) {
        guard check < Self.backupFlagCheckDelays.count else {
            return
        }
        Self.backupFlagQueue.later(library: backupFlagLibraryKey, request: request, after: Self.backupFlagCheckDelays[check]) { [self] in
            guard (try? Self.readBackupFlag(at: baseDirectory)) == false else {
                return
            }
            let notAsWritten = backupFlagsNotAsWritten(includingSongs: includingSongs)
            guard !notAsWritten.isEmpty else {
                checkBackupFlagsLater(includingSongs: includingSongs, request: request, check: check + 1, rewrites: rewrites)
                return
            }
            let names = notAsWritten.joined(separator: ",")
            guard rewrites < Self.backupFlagRewriteLimit else {
                for item in songBackupDirectories.reversed() {
                    _ = try? Self.writeBackupFlag(true, at: item)
                }
                logger.error("LibraryPaths", "backup flags still not as written after \(rewrites) rewrites path=\(names) includingSongs=\(includingSongs), the songs and their databases stay out until the next change")
                return
            }
            logger.error("LibraryPaths", "backup flags not as written path=\(names) includingSongs=\(includingSongs), writing them again")
            let applied = writeBackupExclusion(
                includingSongs: includingSongs,
                writeFlag: Self.writeBackupFlag,
                readFlag: Self.readBackupFlag,
                afterEachChange: { _ in },
            )
            if applied {
                checkBackupFlagsLater(includingSongs: includingSongs, request: request, rewrites: rewrites + 1)
            }
        }
    }

    /// Names of the items of the library folder whose flags do not read as
    /// a change for `includingSongs` writes them; an item that is gone
    /// needs none.
    private func backupFlagsNotAsWritten(includingSongs: Bool) -> [String] {
        let songNames = includingSongs ? Set(songBackupDirectories.map(\.lastPathComponent)) : []
        var expected: [(url: URL, isExcluded: Bool)] = []
        let items = (try? FileManager.default.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil)) ?? []
        for item in items {
            expected.append((item, !songNames.contains(item.lastPathComponent)))
        }
        let recovered = DatabaseRecovery.recoveredDirectory(paths: self)
        if FileManager.default.fileExists(atPath: recovered.path) {
            expected.append((recovered, true))
        }
        return expected.compactMap { item in
            guard let flag = try? Self.readBackupFlag(at: item.url), flag != item.isExcluded else {
                return nil
            }
            return item.url.lastPathComponent
        }
    }

    // MARK: - Restore check

    /// Notes whether the library was checked against its song files since
    /// it was last restored from a backup. It sits in `Incoming/`, which
    /// never goes into a backup, so a restored library comes back without
    /// it.
    var restoreCheckMarkerURL: URL {
        incomingDirectory.appendingPathComponent(".library-restore-check", isDirectory: false)
    }

    enum RestoreCheck: String {
        /// The databases came back without the marker: a backup's copy of
        /// the songs and of their databases may not match.
        case pending
        case done
    }

    /// Whether the library databases came back from a backup and are not
    /// checked against the song files yet (`DatabaseManager` does it).
    var isRestoreCheckPending: Bool {
        (try? String(contentsOf: restoreCheckMarkerURL, encoding: .utf8)) == RestoreCheck.pending.rawValue
    }

    func finishRestoreCheck() {
        writeRestoreCheck(.done)
    }

    /// For a library without the marker: a new library, or one an earlier
    /// build kept out of backups as a whole, was not restored; databases
    /// that are already there in a library folder without that flag may
    /// have come from a backup. `nil` when the marker is there.
    private func restoreCheckForUnmarkedLibrary() -> RestoreCheck? {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: restoreCheckMarkerURL.path) else {
            return nil
        }
        let databasesExist = [indexDatabaseURL, stateDatabaseURL].contains { fileManager.fileExists(atPath: $0.path) }
        guard databasesExist else {
            return .done
        }
        let base = URL(fileURLWithPath: baseDirectory.path, isDirectory: true)
        let keptOutAsWhole = (try? base.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true
        return keptOutAsWhole ? .done : .pending
    }

    private func writeRestoreCheck(_ check: RestoreCheck) {
        do {
            try FileManager.default.createDirectory(at: incomingDirectory, withIntermediateDirectories: true)
            try Data(check.rawValue.utf8).write(to: restoreCheckMarkerURL, options: .atomic)
            logger.info("LibraryPaths", "restore check \(check.rawValue)")
        } catch {
            logger.error("LibraryPaths", "restore check write failed error=\(error.localizedDescription)")
        }
    }

    private static func migrateFromApplicationSupportIfNeeded(to newBase: URL, logger: DatabaseLogger) {
        guard let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
        ).first else {
            return
        }

        let oldBase = appSupport.appendingPathComponent("OfflineLibrary", isDirectory: true)
        guard FileManager.default.fileExists(atPath: oldBase.path) else {
            return
        }

        guard !FileManager.default.fileExists(atPath: newBase.path) else {
            try? FileManager.default.removeItem(at: oldBase)
            logger.info("LibraryPaths", "Application Support migration skipped because new base already exists")
            return
        }

        do {
            try FileManager.default.createDirectory(
                at: newBase.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil,
            )
            try FileManager.default.moveItem(at: oldBase, to: newBase)
            logger.info("LibraryPaths", "Migrated OfflineLibrary from Application Support")
        } catch {
            logger.error("LibraryPaths", "Application Support migration failed error=\(error.localizedDescription)")
        }
    }

    private func migrateLegacyCacheDirectoriesIfNeeded() {
        let migrations: [(from: URL, to: URL)] = [
            (
                baseDirectory.appendingPathComponent("ArtworkCache", isDirectory: true),
                artworkCacheDirectory,
            ),
            (
                baseDirectory.appendingPathComponent("LyricsCache", isDirectory: true),
                lyricsCacheDirectory,
            ),
        ]

        for migration in migrations {
            guard FileManager.default.fileExists(atPath: migration.from.path) else {
                continue
            }
            guard !FileManager.default.fileExists(atPath: migration.to.path) else {
                continue
            }

            do {
                try FileManager.default.createDirectory(
                    at: migration.to.deletingLastPathComponent(),
                    withIntermediateDirectories: true,
                    attributes: nil,
                )
                try FileManager.default.moveItem(at: migration.from, to: migration.to)
                logger.info("LibraryPaths", "Migrated legacy directory from \(migration.from.lastPathComponent)")
            } catch {
                logger.error("LibraryPaths", "Legacy directory migration failed source=\(migration.from.path) error=\(error.localizedDescription)")
            }
        }
    }
}
