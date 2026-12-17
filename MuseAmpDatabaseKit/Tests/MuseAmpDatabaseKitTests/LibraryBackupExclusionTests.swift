//
//  LibraryBackupExclusionTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing

@Suite(.serialized)
struct LibraryBackupExclusionTests {
    @Test
    func `off keeps every item of the library out of backups, the songs too, and leaves the library folder unflagged`() throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()

        #expect(try !isExcluded(library.paths.baseDirectory))
        for item in library.items {
            #expect(try isExcluded(item), "\(item.lastPathComponent) stays out")
        }
    }

    @Test
    func `on lets the songs and their library databases into backups and keeps the rest out`() throws {
        let library = try BackupTestLibrary(includesSongsInBackup: true)
        try library.paths.ensureDirectoriesExist()

        #expect(try !isExcluded(library.paths.baseDirectory))
        #expect(try !isExcluded(library.paths.audioDirectory))
        #expect(try !isExcluded(library.paths.databaseDirectory))
        for item in library.items where !library.songItems.contains(item) {
            #expect(try isExcluded(item), "\(item.lastPathComponent) stays out")
        }
    }

    @Test
    func `a library flagged as a whole by an earlier build moves its flag to the items without a moment where one goes in`() throws {
        for includesSongs in [false, true] {
            let library = try BackupTestLibrary(includesSongsInBackup: includesSongs)
            try library.paths.ensureDirectoriesExist()
            try library.flagAsEarlierBuildsDid()
            #expect(try isExcluded(library.paths.baseDirectory))

            var changes = 0
            library.paths.applyBackupExclusion(includingSongs: includesSongs) { changed in
                changes += 1
                let folderIsOut = (try? isExcluded(library.paths.baseDirectory)) ?? false
                for item in library.items where !(includesSongs && library.songItems.contains(item)) {
                    let itemIsOut = (try? isExcluded(item)) ?? false
                    #expect(itemIsOut || folderIsOut, "\(item.lastPathComponent) went into backups after \(changed.lastPathComponent) changed")
                }
            }

            #expect(changes > library.items.count)
            #expect(try !isExcluded(library.paths.baseDirectory))
            for item in library.items {
                let goesIn = includesSongs && library.songItems.contains(item)
                #expect(try isExcluded(item) == !goesIn, "\(item.lastPathComponent)")
            }
        }
    }

    @Test
    func `the next launch of an earlier build's library gives the off layout`() throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()
        try library.flagAsEarlierBuildsDid()

        try LibraryPaths(baseDirectory: library.paths.baseDirectory).ensureDirectoriesExist()

        #expect(try !isExcluded(library.paths.baseDirectory))
        for item in library.items {
            #expect(try isExcluded(item), "\(item.lastPathComponent) stays out")
        }
    }

    @Test
    func `turning songs on and off changes only the songs and their databases`() throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()
        let offLayout = try library.flags()

        library.paths.applyBackupExclusion(includingSongs: true)
        let onLayout = try library.flags()
        let changed = Set(offLayout.keys.filter { offLayout[$0] != onLayout[$0] })
        #expect(changed == ["Audio", "Database"])
        #expect(onLayout["Audio"] == false)
        #expect(onLayout["Database"] == false)

        library.paths.applyBackupExclusion(includingSongs: false)
        #expect(try library.flags() == offLayout)
    }

    @Test
    func `an item that cannot be flagged keeps the whole library out`() throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()
        try library.flagAsEarlierBuildsDid()
        let locked = library.paths.baseDirectory.appendingPathComponent("locked.json", isDirectory: false)
        try Data("{}".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }

        library.paths.applyBackupExclusion(includingSongs: true)

        // Whether or not the system lets the read-only file be flagged,
        // nothing that stays out may go in.
        let folderIsOut = try isExcluded(library.paths.baseDirectory)
        for item in library.items + [locked] where !library.songItems.contains(item) {
            let itemIsOut = try isExcluded(item)
            #expect(itemIsOut || folderIsOut, "\(item.lastPathComponent)")
        }
    }

    @Test
    func `the database manager applies the choice it was given when it opens the library`() throws {
        let library = try BackupTestLibrary(includesSongsInBackup: true)
        let manager = DatabaseManager(
            baseDirectory: library.paths.baseDirectory,
            includesSongsInBackup: true,
            dependencies: RuntimeDependencies(inspectAudioFile: { _ in throw CocoaError(.fileReadUnknown) }),
        )
        try manager.initializeSynchronously()

        #expect(manager.paths.includesSongsInBackup)
        #expect(try !isExcluded(library.paths.baseDirectory))
        #expect(try !isExcluded(library.paths.audioDirectory))
        #expect(try !isExcluded(library.paths.databaseDirectory))
        #expect(try isExcluded(library.paths.logsDirectory))
        #expect(try isExcluded(library.paths.lyricsCacheDirectory))
    }
}

/// A library in a temporary folder, with the files the app keeps next to
/// its folders. Removed with the value.
private final class BackupTestLibrary {
    let paths: LibraryPaths

    init(includesSongsInBackup: Bool = false) throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("MuseAmpBackupTests-\(UUID().uuidString)", isDirectory: true)
        paths = LibraryPaths(baseDirectory: base, includesSongsInBackup: includesSongsInBackup)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: paths.playbackStateURL)
        try Data("[]".utf8).write(to: paths.playHistoryURL)
    }

    deinit {
        try? FileManager.default.removeItem(at: paths.baseDirectory)
    }

    /// Every item the library folder holds after `ensureDirectoriesExist()`.
    var items: [URL] {
        [
            paths.audioDirectory,
            paths.databaseDirectory,
            paths.incomingDirectory,
            paths.logsDirectory,
            paths.lyricsCacheDirectory,
            paths.baseDirectory.appendingPathComponent("Caches", isDirectory: true),
            paths.playbackStateURL,
            paths.playHistoryURL,
        ]
    }

    var songItems: [URL] {
        [paths.audioDirectory, paths.databaseDirectory]
    }

    /// The flag on the library folder only, as builds before the switch
    /// left it.
    func flagAsEarlierBuildsDid() throws {
        for item in items {
            try setExcluded(false, item)
        }
        try setExcluded(true, paths.baseDirectory)
    }

    /// Each item's flag by name, the library folder's under "".
    func flags() throws -> [String: Bool] {
        var result = try ["": isExcluded(paths.baseDirectory)]
        for item in items {
            result[item.lastPathComponent] = try isExcluded(item)
        }
        return result
    }

    private func setExcluded(_ isExcluded: Bool, _ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = isExcluded
        try url.setResourceValues(values)
    }
}

/// Read from a new URL each time, so no cached value answers.
private func isExcluded(_ url: URL) throws -> Bool {
    let fresh = URL(fileURLWithPath: url.path)
    return try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
}
