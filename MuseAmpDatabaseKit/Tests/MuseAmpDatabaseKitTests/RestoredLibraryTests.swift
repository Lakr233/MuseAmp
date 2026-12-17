//
//  RestoredLibraryTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing
@preconcurrency import WCDBSwift

/// A backup copies the library file by file and leaves out every item that
/// carries the backup flag, so a restored library's databases and songs may
/// not match: the songs can change between the two copies.
@Suite(.serialized)
struct RestoredLibraryTests {
    @Test
    func `a restored library drops the rows of songs that did not come back, adds songs without rows, and keeps every file and playlist`() async throws {
        let device = TemporaryLibraries()
        let original = device.library("original", includesSongs: true)
        let manager = original.makeManager()
        try await manager.initialize()
        #expect(!original.paths.isRestoreCheckPending, "a new library needs no check")
        for trackID in ["t1", "t2", "t3"] {
            try original.addFile("album/\(trackID).m4a")
        }
        _ = try await manager.send(.rebuildIndex(pruneInvalidFiles: false))
        let created = try await manager.send(.createPlaylist(name: "Mix"))
        guard case let .createdPlaylist(playlist) = created else {
            Issue.record("expected a playlist")
            return
        }
        _ = try await manager.send(.addPlaylistEntries(
            ["t1", "t2"].map { PlaylistEntry(trackID: $0, title: $0, artistName: "Artist", albumID: "album") },
            playlistID: playlist.id,
        ))
        let playlists = try manager.fetchPlaylists()

        let restored = try device.restore(original, as: "restored", includesSongs: true)
        // The backup copied the databases before one song was removed and
        // another was added, and a download was still being written.
        try FileManager.default.removeItem(at: restored.paths.absoluteAudioURL(for: "album/t2.m4a"))
        try restored.addFile("album/t9.m4a")
        try restored.addFile("album/t4.m4a.tmp")
        let files = restored.audioFiles()

        let reopened = restored.makeManager()
        try await reopened.initialize()
        try await reopened.maintainBrowseIndexIfNeeded()

        #expect(try Set(reopened.allTracks().map(\.trackID)) == ["t1", "t3", "t9"])
        #expect(restored.audioFiles() == files, "no file is removed")
        #expect(try reopened.fetchPlaylists() == playlists)
        #expect(!restored.paths.isRestoreCheckPending, "the check runs once")
    }

    @Test
    func `a library restored from a backup taken with the switch off is empty and consistent`() async throws {
        let device = TemporaryLibraries()
        let original = device.library("original", includesSongs: false)
        let manager = original.makeManager()
        try await manager.initialize()
        try original.addFile("album/t1.m4a")
        _ = try await manager.send(.rebuildIndex(pruneInvalidFiles: false))
        _ = try await manager.send(.createPlaylist(name: "Mix"))

        let restored = try device.restore(original, as: "restored", includesSongs: false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: restored.paths.baseDirectory.path).isEmpty)

        let reopened = restored.makeManager()
        try await reopened.initialize()
        try await reopened.maintainBrowseIndexIfNeeded()

        #expect(try reopened.allTracks().isEmpty)
        #expect(try reopened.fetchPlaylists().isEmpty)
        #expect(restored.audioFiles().isEmpty)
        #expect(!restored.paths.isRestoreCheckPending)
    }

    @Test
    func `a library an earlier build kept out of backups as a whole is not checked`() async throws {
        let device = TemporaryLibraries()
        let library = device.library("library", includesSongs: false)
        do {
            let manager = library.makeManager()
            try await manager.initialize()
            try library.addFile("album/t1.m4a")
            try library.addFile("album/t2.m4a")
            _ = try await manager.send(.rebuildIndex(pruneInvalidFiles: false))
        }
        try library.leaveAsEarlierBuildsDid()
        // A check would drop this song's row.
        try FileManager.default.removeItem(at: library.paths.absoluteAudioURL(for: "album/t2.m4a"))

        let reopened = library.makeManager()
        try await reopened.initialize()
        try await reopened.maintainBrowseIndexIfNeeded()

        #expect(try Set(reopened.allTracks().map(\.trackID)) == ["t1", "t2"])
        #expect(!library.paths.isRestoreCheckPending)
        #expect(FileManager.default.fileExists(atPath: library.paths.restoreCheckMarkerURL.path))
    }
}

/// Libraries in one temporary folder, removed with the value.
private final class TemporaryLibraries {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("MuseAmpRestoreTests-\(UUID().uuidString)", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func library(_ name: String, includesSongs: Bool) -> TestLibrary {
        TestLibrary(paths: LibraryPaths(
            baseDirectory: root.appendingPathComponent(name, isDirectory: true),
            includesSongsInBackup: includesSongs,
        ))
    }

    /// What restoring a backup of `source` gives: every item without the
    /// backup flag, copied while the databases are closed.
    func restore(_ source: TestLibrary, as name: String, includesSongs: Bool) throws -> TestLibrary {
        let target = library(name, includesSongs: includesSongs)
        let databases = [source.paths.indexDatabaseURL, source.paths.stateDatabaseURL, source.paths.catalogCacheDatabaseURL]
            .map { WCDBSwift.Database(at: $0.path) }
        var failure: (any Error)?
        func copyWhileClosed(_ remaining: ArraySlice<WCDBSwift.Database>) {
            guard let database = remaining.first else {
                do {
                    try Self.copyItemsWithoutBackupFlag(from: source.paths.baseDirectory, to: target.paths.baseDirectory)
                } catch {
                    failure = error
                }
                return
            }
            do {
                try database.close(onClosed: { copyWhileClosed(remaining.dropFirst()) })
            } catch {
                failure = failure ?? error
            }
        }
        copyWhileClosed(databases[...])
        if let failure {
            throw failure
        }
        return target
    }

    private static func copyItemsWithoutBackupFlag(from source: URL, to target: URL) throws {
        guard try !isExcluded(source) else {
            return
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for item in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey]) {
            guard try !isExcluded(item) else {
                continue
            }
            let destination = target.appendingPathComponent(item.lastPathComponent)
            if try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try copyItemsWithoutBackupFlag(from: item, to: destination)
            } else {
                try FileManager.default.copyItem(at: item, to: destination)
            }
        }
    }
}

private struct TestLibrary {
    let paths: LibraryPaths

    /// Reads each song's track and album from its path.
    func makeManager() -> DatabaseManager {
        DatabaseManager(
            baseDirectory: paths.baseDirectory,
            includesSongsInBackup: paths.includesSongsInBackup,
            dependencies: RuntimeDependencies(inspectAudioFile: { url in
                let trackID = url.deletingPathExtension().lastPathComponent
                let albumID = url.deletingLastPathComponent().lastPathComponent
                return AudioFileInspection(
                    metadata: ImportedTrackMetadata(
                        trackID: trackID,
                        albumID: albumID,
                        title: trackID,
                        artistName: "Artist",
                        albumTitle: albumID,
                        sourceKind: .downloaded,
                    ),
                    embeddedArtwork: nil,
                )
            }),
        )
    }

    func addFile(_ relativePath: String) throws {
        let url = paths.absoluteAudioURL(for: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture-audio-\(relativePath)".utf8).write(to: url)
    }

    /// Every file under `Audio/`, by its path there.
    func audioFiles() -> Set<String> {
        guard let enumerator = FileManager.default.enumerator(at: paths.audioDirectory, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return []
        }
        var files = Set<String>()
        for case let url as URL in enumerator where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            files.insert(paths.relativeAudioPath(for: url))
        }
        return files
    }

    /// The flag on the library folder only, and no marker, as builds
    /// before the switch left a library. Written in one turn of the
    /// library's flag changes, so a later reading of the flags of the last
    /// launch does not land in the middle; it leaves a library folder
    /// flagged as a whole alone.
    func leaveAsEarlierBuildsDid() throws {
        try FileManager.default.removeItem(at: paths.restoreCheckMarkerURL)
        let items = try FileManager.default.contentsOfDirectory(at: paths.baseDirectory, includingPropertiesForKeys: nil)
        try LibraryPaths.backupFlagQueue.inTurn {
            for item in items {
                try LibraryPaths.writeBackupFlag(false, at: item)
            }
            try LibraryPaths.writeBackupFlag(true, at: paths.baseDirectory)
        }
    }
}

/// Read from a new URL each time, so no cached value answers.
private func isExcluded(_ url: URL) throws -> Bool {
    let fresh = URL(fileURLWithPath: url.path)
    return try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
}
