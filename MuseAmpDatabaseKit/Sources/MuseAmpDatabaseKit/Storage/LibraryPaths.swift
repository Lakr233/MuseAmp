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

    /// What goes into backups while songs are included: the songs, and the
    /// databases that list them and hold the playlists. Nothing rebuilds the
    /// library from the song files at launch (only a damaged index is
    /// rebuilt), so songs restored without their databases would not show.
    public var songBackupDirectories: [URL] {
        [audioDirectory, databaseDirectory]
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
    }

    /// Keeps the library out of backups, except the songs and their
    /// databases (`songBackupDirectories`) when `includingSongs`.
    ///
    /// The flag sits on each item of the library folder, not on the folder:
    /// a flag on a folder covers everything inside it. Builds before this
    /// one flagged the folder. Every item that stays out is flagged before
    /// that flag is cleared, so nothing that was kept out goes in, even for
    /// a moment; when an item cannot be flagged, the folder keeps its flag
    /// and the whole library stays out, as before.
    ///
    /// A file written into the library folder later flags itself: an atomic
    /// write replaces the file, and the flag with it.
    public func applyBackupExclusion(includingSongs: Bool) {
        applyBackupExclusion(includingSongs: includingSongs) { _ in }
    }

    /// `afterEachChange` runs after each flag is written, with its item;
    /// tests read the flags there.
    func applyBackupExclusion(includingSongs: Bool, afterEachChange: (URL) -> Void) {
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil)
        } catch {
            logger.error("LibraryPaths", "applyBackupExclusion list failed path=\(baseDirectory.path) error=\(error.localizedDescription)")
            return
        }
        let includedNames = includingSongs ? Set(songBackupDirectories.map(\.lastPathComponent)) : []
        let included = items.filter { includedNames.contains($0.lastPathComponent) }
        let excluded = items.filter { !includedNames.contains($0.lastPathComponent) }

        var everyItemFlagged = true
        for item in excluded {
            everyItemFlagged = setExcludedFromBackup(true, at: item) && everyItemFlagged
            afterEachChange(item)
        }
        guard everyItemFlagged else {
            setExcludedFromBackup(true, at: baseDirectory)
            afterEachChange(baseDirectory)
            logger.error("LibraryPaths", "applyBackupExclusion kept the whole library out of backups, an item could not be flagged")
            return
        }
        setExcludedFromBackup(false, at: baseDirectory)
        afterEachChange(baseDirectory)
        for item in included {
            setExcludedFromBackup(false, at: item)
            afterEachChange(item)
        }
        logger.info("LibraryPaths", "applyBackupExclusion includingSongs=\(includingSongs) excluded=\(excluded.count) included=\(included.count)")
    }

    @discardableResult
    private func setExcludedFromBackup(_ isExcluded: Bool, at url: URL) -> Bool {
        var mutableURL = url
        do {
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = isExcluded
            try mutableURL.setResourceValues(resourceValues)
            return true
        } catch {
            logger.error("LibraryPaths", "setExcludedFromBackup failed path=\(url.path) excluded=\(isExcluded) error=\(error.localizedDescription)")
            return false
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
