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

        #expect(settles(library.paths.baseDirectory, excluded: false))
        for item in library.items {
            #expect(settles(item, excluded: true), "\(item.lastPathComponent) stays out")
        }
    }

    @Test
    func `on lets the songs and their library databases into backups and keeps the rest out, damaged database copies too`() throws {
        let library = try BackupTestLibrary(includesSongsInBackup: true)
        let recovered = library.paths.databaseDirectory.appendingPathComponent("Recovered", isDirectory: true)
        try FileManager.default.createDirectory(at: recovered, withIntermediateDirectories: true)
        try library.paths.ensureDirectoriesExist()

        #expect(settles(library.paths.baseDirectory, excluded: false))
        #expect(settles(library.paths.audioDirectory, excluded: false))
        #expect(settles(library.paths.databaseDirectory, excluded: false))
        #expect(settles(recovered, excluded: true))
        for item in library.items where !library.songItems.contains(item) {
            #expect(settles(item, excluded: true), "\(item.lastPathComponent) stays out")
        }
    }

    @Test
    func `a library flagged as a whole by an earlier build moves its flag to the items without a moment where one goes in`() throws {
        for includesSongs in [false, true] {
            let library = try BackupTestLibrary(includesSongsInBackup: includesSongs)
            try library.leaveAsEarlierBuildsDid()
            #expect(settles(library.paths.baseDirectory, excluded: true))

            var changes = 0
            let applied = library.paths.applyBackupExclusion(
                includingSongs: includesSongs,
                writeFlag: LibraryPaths.writeBackupFlag,
                afterEachChange: { changed in
                    changes += 1
                    let folderIsOut = (try? isExcluded(library.paths.baseDirectory)) ?? false
                    for item in library.items where !(includesSongs && library.songItems.contains(item)) {
                        let itemIsOut = (try? isExcluded(item)) ?? false
                        #expect(itemIsOut || folderIsOut, "\(item.lastPathComponent) went into backups after \(changed.lastPathComponent) changed")
                    }
                },
            )

            #expect(applied)
            #expect(changes > library.items.count)
            #expect(settles(library.paths.baseDirectory, excluded: false))
            for item in library.items {
                let goesIn = includesSongs && library.songItems.contains(item)
                #expect(settles(item, excluded: !goesIn), "\(item.lastPathComponent)")
            }
        }
    }

    @Test
    func `the next launch of an earlier build's library gives the off layout`() throws {
        let library = try BackupTestLibrary()
        try library.leaveAsEarlierBuildsDid()

        try LibraryPaths(baseDirectory: library.paths.baseDirectory).ensureDirectoriesExist()

        #expect(settles(library.paths.baseDirectory, excluded: false))
        for item in library.items {
            #expect(settles(item, excluded: true), "\(item.lastPathComponent) stays out")
        }
    }

    @Test
    func `turning songs on and off changes only the songs and their databases`() throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()
        let offLayout = library.layout(songsIn: false)
        let onLayout = library.layout(songsIn: true)
        #expect(Set(offLayout.keys.filter { offLayout[$0] != onLayout[$0] }) == ["Audio", "Database"])
        #expect(library.flagsSettle(to: offLayout))

        #expect(library.paths.applyBackupExclusion(includingSongs: true))
        #expect(library.flagsSettle(to: onLayout))

        #expect(library.paths.applyBackupExclusion(includingSongs: false))
        #expect(library.flagsSettle(to: offLayout))
    }

    @Test
    func `the databases go in before the songs`() throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()
        var cleared: [String] = []

        let applied = library.paths.applyBackupExclusion(includingSongs: true) { isExcluded, url in
            if !isExcluded {
                cleared.append(url.lastPathComponent)
            }
            try LibraryPaths.writeBackupFlag(isExcluded, at: url)
        }

        #expect(applied)
        #expect(cleared == [library.paths.baseDirectory.lastPathComponent, "Database", "Audio"])
    }

    @Test(arguments: ["Database", "Audio"])
    func `when the databases or the songs cannot go in, both stay out`(failing: String) throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()
        var cleared: [String] = []

        let applied = library.paths.applyBackupExclusion(includingSongs: true) { isExcluded, url in
            if !isExcluded {
                cleared.append(url.lastPathComponent)
                if url.lastPathComponent == failing {
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
            try LibraryPaths.writeBackupFlag(isExcluded, at: url)
        }

        #expect(!applied)
        #expect(settles(library.paths.audioDirectory, excluded: true))
        #expect(settles(library.paths.databaseDirectory, excluded: true))
        // The songs are never let in while the databases stay out.
        if failing == "Database" {
            #expect(!cleared.contains("Audio"))
        }
        for item in library.items {
            #expect(settles(item, excluded: true), "\(item.lastPathComponent) stays out")
        }
    }

    @Test(arguments: ["Database", "Audio"])
    func `a clear that does not read back keeps the songs and their databases out`(failing: String) throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()
        var cleared: [String] = []

        let applied = library.paths.applyBackupExclusion(
            includingSongs: true,
            writeFlag: { isExcluded, url in
                if !isExcluded {
                    cleared.append(url.lastPathComponent)
                }
                try LibraryPaths.writeBackupFlag(isExcluded, at: url)
            },
            readFlag: { url in
                // Reads back as still flagged, as a clear that did not hold.
                if url.lastPathComponent == failing {
                    return true
                }
                return try LibraryPaths.readBackupFlag(at: url)
            },
        )

        #expect(!applied)
        #expect(settles(library.paths.audioDirectory, excluded: true))
        #expect(settles(library.paths.databaseDirectory, excluded: true))
        if failing == "Database" {
            #expect(!cleared.contains("Audio"))
        }
        for item in library.items {
            #expect(settles(item, excluded: true), "\(item.lastPathComponent) stays out")
        }
    }

    @Test
    func `an item whose flag does not read back keeps the whole library out`() throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()

        let applied = library.paths.applyBackupExclusion(
            includingSongs: true,
            writeFlag: LibraryPaths.writeBackupFlag,
            readFlag: { url in
                if url.lastPathComponent == "Logs" {
                    return false
                }
                return try LibraryPaths.readBackupFlag(at: url)
            },
        )

        #expect(!applied)
        #expect(settles(library.paths.baseDirectory, excluded: true), "the library folder keeps its flag")
        for item in library.items {
            #expect(settles(item, excluded: true), "\(item.lastPathComponent) stays out with the folder")
        }
    }

    @Test
    func `turning songs off takes the songs out before their databases`() throws {
        let library = try BackupTestLibrary(includesSongsInBackup: true)
        try library.paths.ensureDirectoriesExist()
        var flagged: [String] = []

        let applied = library.paths.applyBackupExclusion(includingSongs: false) { isExcluded, url in
            if isExcluded {
                flagged.append(url.lastPathComponent)
            }
            try LibraryPaths.writeBackupFlag(isExcluded, at: url)
        }

        #expect(applied)
        #expect(Array(flagged.prefix(2)) == ["Audio", "Database"])
        #expect(settles(library.paths.audioDirectory, excluded: true))
        #expect(settles(library.paths.databaseDirectory, excluded: true))
    }

    @Test
    func `changes of the flags run one at a time, and one asked for while others wait replaces them`() async throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()
        let paths = library.paths
        let probe = FlagWriteProbe()
        let libraryKey = paths.backupFlagLibraryKey

        // The first change holds its turn at its first write.
        let first = onThread {
            paths.applyBackupExclusion(includingSongs: true) { isExcluded, url in
                try probe.write("first", isExcluded, url, holdFirst: true)
            }
        }
        #expect(await poll { probe.isHolding })
        let before = LibraryPaths.backupFlagQueue.requestCount(library: libraryKey)
        let second = onThread {
            paths.applyBackupExclusion(includingSongs: false) { isExcluded, url in
                try probe.write("second", isExcluded, url)
            }
        }
        #expect(await poll { LibraryPaths.backupFlagQueue.requestCount(library: libraryKey) == before + 1 })
        let third = onThread {
            paths.applyBackupExclusion(includingSongs: true) { isExcluded, url in
                try probe.write("third", isExcluded, url)
            }
        }
        #expect(await poll { LibraryPaths.backupFlagQueue.requestCount(library: libraryKey) == before + 2 })
        probe.release()

        let results = await [first.value, second.value, third.value]

        #expect(results == [true, true, true])
        #expect(probe.writes(by: "first") > 0)
        #expect(probe.writes(by: "second") == 0, "replaced before its turn")
        #expect(probe.writes(by: "third") > 0)
        #expect(probe.mostAtOnce == 1)
        // The flags end as asked for last: songs in.
        #expect(settles(paths.audioDirectory, excluded: false))
        #expect(settles(paths.databaseDirectory, excluded: false))
        #expect(settles(paths.logsDirectory, excluded: true))
    }

    @Test
    func `changes asked for from many threads at once never overlap and end as asked for last`() async throws {
        let library = try BackupTestLibrary()
        try library.paths.ensureDirectoriesExist()
        let paths = library.paths
        let probe = FlagWriteProbe()

        await withTaskGroup(of: Void.self) { group in
            for index in 0 ..< 24 {
                group.addTask {
                    _ = await onThread {
                        paths.applyBackupExclusion(includingSongs: index.isMultiple(of: 2)) { isExcluded, url in
                            try probe.write("change \(index)", isExcluded, url)
                        }
                    }.value
                }
            }
        }
        #expect(probe.mostAtOnce == 1)

        // Whatever ran, the next change asked for is the one that holds.
        #expect(paths.applyBackupExclusion(includingSongs: true))
        #expect(settles(paths.audioDirectory, excluded: false))
        #expect(settles(paths.databaseDirectory, excluded: false))
        #expect(paths.applyBackupExclusion(includingSongs: false))
        #expect(settles(paths.audioDirectory, excluded: true))
        #expect(settles(paths.databaseDirectory, excluded: true))
    }

    @Test
    func `an item that cannot be flagged keeps the whole library out`() throws {
        for includesSongs in [false, true] {
            let library = try BackupTestLibrary()
            try library.leaveAsEarlierBuildsDid()

            let applied = library.paths.applyBackupExclusion(includingSongs: includesSongs) { isExcluded, url in
                if url.lastPathComponent == "Logs" {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try LibraryPaths.writeBackupFlag(isExcluded, at: url)
            }

            #expect(!applied)
            #expect(settles(library.paths.baseDirectory, excluded: true), "the library folder keeps its flag")
            for item in library.items {
                #expect(settles(item, excluded: true), "\(item.lastPathComponent) stays out with the folder")
            }
        }
    }

    @Test
    func `an item that is gone before its flag is written needs none`() throws {
        let library = try BackupTestLibrary(includesSongsInBackup: true)
        try library.paths.ensureDirectoriesExist()
        let vanishing = library.paths.baseDirectory.appendingPathComponent("play-history.json.tmp", isDirectory: false)
        try Data("[]".utf8).write(to: vanishing)

        let applied = library.paths.applyBackupExclusion(includingSongs: true) { isExcluded, url in
            if url.lastPathComponent == vanishing.lastPathComponent {
                // An atomic write renamed it away after the folder was listed.
                try FileManager.default.removeItem(at: url)
            }
            try LibraryPaths.writeBackupFlag(isExcluded, at: url)
        }

        #expect(applied)
        #expect(settles(library.paths.baseDirectory, excluded: false))
        #expect(settles(library.paths.audioDirectory, excluded: false))
        #expect(settles(library.paths.databaseDirectory, excluded: false))
    }

    @Test
    func `a damaged database set aside while the databases go into backups stays out`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        try fixture.corruptHeader(of: fixture.paths.indexDatabaseURL)

        let manager = DatabaseManager(
            baseDirectory: fixture.rootURL,
            includesSongsInBackup: true,
            dependencies: RuntimeDependencies(inspectAudioFile: { _ in throw CocoaError(.fileReadUnknown) }),
        )
        try await manager.initialize()

        #expect(manager.recoveryReport.indexRecreated)
        #expect(!fixture.recoveredFiles().isEmpty)
        #expect(settles(fixture.recoveredDirectory, excluded: true))
        #expect(settles(fixture.paths.databaseDirectory, excluded: false))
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
        #expect(settles(library.paths.baseDirectory, excluded: false))
        #expect(settles(library.paths.audioDirectory, excluded: false))
        #expect(settles(library.paths.databaseDirectory, excluded: false))
        #expect(settles(library.paths.logsDirectory, excluded: true))
        #expect(settles(library.paths.lyricsCacheDirectory, excluded: true))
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

    /// The library as builds before the switch left it: its folders, never
    /// flagged, in a library folder flagged as a whole.
    func leaveAsEarlierBuildsDid() throws {
        let directories = [
            paths.audioDirectory,
            paths.incomingDirectory,
            paths.databaseDirectory,
            paths.logsDirectory,
            paths.artworkCacheDirectory,
            paths.lyricsCacheDirectory,
        ]
        for directory in directories {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try setExcluded(true, paths.baseDirectory)
    }

    /// The flags the library should end with, by name as in `flags()`:
    /// every item out but the songs and their databases when `songsIn`.
    func layout(songsIn: Bool) -> [String: Bool] {
        var result = ["": false]
        for item in items {
            result[item.lastPathComponent] = !(songsIn && songItems.contains(item))
        }
        return result
    }

    /// Whether the flags come to read as `layout` within thirty seconds;
    /// see `settles(_:excluded:)`.
    func flagsSettle(to layout: [String: Bool]) -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while (try? flags()) != layout, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        return (try? flags()) == layout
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

/// Whether the flag of `url` comes to read `excluded` within thirty
/// seconds. On a Mac the system writes each flag again a moment after the
/// call, earlier values first, so a flag read at once may still show the
/// value before; the tests read what it settles to.
private func settles(_ url: URL, excluded: Bool) -> Bool {
    let deadline = Date().addingTimeInterval(30)
    while (try? isExcluded(url)) != excluded, Date() < deadline {
        Thread.sleep(forTimeInterval: 0.01)
    }
    return (try? isExcluded(url)) == excluded
}

/// Read afresh, in turn with the changes of the flags. An item in a
/// flagged folder reads as excluded too.
private func isExcluded(_ url: URL) throws -> Bool {
    guard let flag = LibraryPaths.backupFlags(of: [url]).first ?? nil else {
        throw CocoaError(.fileReadUnknown)
    }
    return flag
}

/// Counts the flag writes of each change and how many ran at once; the
/// write marked `holdFirst` waits for `release()`.
private final class FlagWriteProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var holding = false
    private var held = false
    private var inside = 0
    private var most = 0
    private var counts: [String: Int] = [:]

    var isHolding: Bool {
        lock.withLock { holding }
    }

    var mostAtOnce: Int {
        lock.withLock { most }
    }

    func writes(by change: String) -> Int {
        lock.withLock { counts[change, default: 0] }
    }

    func release() {
        gate.signal()
    }

    func write(_ change: String, _ isExcluded: Bool, _ url: URL, holdFirst: Bool = false) throws {
        let hold = lock.withLock {
            inside += 1
            most = max(most, inside)
            counts[change, default: 0] += 1
            guard holdFirst, !held else {
                return false
            }
            held = true
            holding = true
            return true
        }
        defer { lock.withLock { inside -= 1 } }
        if hold {
            gate.wait()
        }
        try LibraryPaths.writeBackupFlag(isExcluded, at: url)
        // A little time inside, so overlapping changes would show.
        Thread.sleep(forTimeInterval: 0.001)
    }
}

/// Runs `body` on a thread of its own, so a change that waits for its turn
/// blocks no task.
private func onThread<T: Sendable>(_ body: @escaping @Sendable () -> T) -> Task<T, Never> {
    Task {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: body())
            }
        }
    }
}

/// Polls `condition` for up to thirty seconds, which a loaded CI machine
/// may need.
private func poll(_ condition: @escaping @Sendable () -> Bool) async -> Bool {
    for _ in 0 ..< 3000 {
        if condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}
