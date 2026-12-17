//
//  RecoveryTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing
@preconcurrency import WCDBSwift

@Suite(.serialized)
struct RecoveryTests {
    @Test
    func `damaged index is set aside, created_at and credits salvaged, library rebuilt`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v2DowngradedByV1.install(into: fixture.paths)
        let rows = try fixture.frozenRows()
        try await fixture.createAudioFiles(for: rows)
        try fixture.corruptPage(of: fixture.paths.indexDatabaseURL, rootOf: IndexStore.metaTableName)

        let manager = await fixture.makeManager()
        try await manager.initialize()
        #expect(manager.recoveryReport.indexRecreated)
        #expect(manager.recoveryReport.stateRecovered == false)
        #expect(fixture.recoveredFiles().contains { $0.hasPrefix("library_index") && $0.hasSuffix(".sqlite") })
        #expect(try manager.fetchPlaylists().count == 3)

        try await manager.maintainBrowseIndexIfNeeded()
        #expect(manager.browseIndexState == .ready)
        let rebuilt = try fixture.frozenRows()
        #expect(rebuilt.map(\.trackID) == rows.map(\.trackID))
        for (old, new) in zip(rows, rebuilt) {
            #expect(old.createdAt == new.createdAt, "created_at of \(old.trackID)")
            #expect(old.title == new.title)
        }
        // The source credits came over from the damaged file. The tags
        // rebuilt from the file say "Mrs. Robinson (Edited)" by "Simon &
        // Garfunkel"; the credits still split it.
        let credits = try manager.credits(forTrackIDs: ["v2-credited"])["v2-credited"] ?? []
        #expect(credits.map(\.name) == ["Paul Simon", "Art Garfunkel"])
        let store = try manager.testIndexStore
        #expect(try store.metaString(BrowseIndexMeta.needsRebuildKey) == nil)
        #expect(try store.recoveredCreatedAt().isEmpty)

        // The recreated index holds after another launch.
        let relaunched = await fixture.makeManager()
        try await relaunched.initialize()
        #expect(relaunched.recoveryReport == .clean)
        #expect(relaunched.browseIndexState == .ready)
    }

    @Test(arguments: [BrowseMaintenancePhase.afterRebuild, .afterCredits, .beforeReady])
    func `rebuild after recovery resumes when stopped`(phase: BrowseMaintenancePhase) async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let rows = try fixture.frozenRows()
        try await fixture.createAudioFiles(for: rows)
        try fixture.corruptHeader(of: fixture.paths.indexDatabaseURL)

        do {
            let manager = await fixture.makeManager()
            try await manager.initialize()
            #expect(manager.recoveryReport.indexRecreated)
            manager.browseFaultHook = { current in
                if current == phase {
                    throw BrowseResumeTests.Stop()
                }
            }
            manager.browseBatchSize = 40
            await #expect(throws: BrowseResumeTests.Stop.self) {
                try await manager.maintainBrowseIndexIfNeeded()
            }
        }
        let manager = await fixture.makeManager()
        try await manager.initialize()
        try await manager.maintainBrowseIndexIfNeeded()
        #expect(manager.browseIndexState == .ready)
        #expect(try fixture.frozenRows().map(\.trackID) == rows.map(\.trackID))
        let snapshot = try BrowseSnapshot(manager.testIndexStore)
        let rebuilt = try await manager.fullRebuildSnapshot()
        #expect(snapshot.difference(from: rebuilt) == nil)
    }

    @Test
    func `a recovered index never prunes artwork or lyrics caches`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        // A cache file for a track whose audio file is gone right now.
        try FileManager.default.createDirectory(at: fixture.paths.artworkCacheDirectory, withIntermediateDirectories: true)
        let artwork = fixture.paths.artworkCacheURL(for: "alb-jay-t1")
        try Data("art".utf8).write(to: artwork)
        try fixture.corruptHeader(of: fixture.paths.indexDatabaseURL)

        let manager = await fixture.makeManager()
        try await manager.initialize()
        try await manager.maintainBrowseIndexIfNeeded()
        #expect(FileManager.default.fileExists(atPath: artwork.path))
    }

    @Test
    func `an index that cannot take the upgrade keeps working on schema 1, then upgrades on a retry`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let rows = try fixture.frozenRows()
        // A view where a new table goes: not damage, the upgrade fails.
        let database = WCDBSwift.Database(at: fixture.paths.indexDatabaseURL.path)
        try database.exec(StatementCreateView().create(view: "albums").as(StatementSelect().select(Column.all()).from("index_meta")))
        database.close()

        let manager = await fixture.makeManager()
        manager.browseRetryDelay = 0.05
        try await manager.initialize()
        #expect(manager.recoveryReport.indexUpgradeDeferred)
        #expect(manager.recoveryReport.indexRecreated == false)
        #expect(fixture.recoveredFiles().isEmpty)
        #expect(try manager.allTracks().count == rows.count)
        let songs = try manager.songs(order: .title)
        #expect(songs.isComplete == false)
        #expect(songs.rows.count == rows.count)
        #expect(try manager.albums(order: .title).rows.isEmpty == false)
        #expect(try manager.artists().rows.isEmpty)
        try await manager.maintainBrowseIndexIfNeeded()

        let store = try manager.testIndexStore
        #expect(try store.schemaVersion() == 1)
        #expect(try fixture.frozenRows() == rows)

        // Once the obstacle is gone, the retry that pass scheduled finishes
        // the upgrade in this session and Artists fills.
        try WCDBSwift.Database(at: fixture.paths.indexDatabaseURL.path).exec(StatementDropView().drop(view: "albums"))
        for _ in 0 ..< 200 where manager.browseIndexState != .ready {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(manager.browseIndexState == .ready)
        #expect(try manager.artists().rows.isEmpty == false)
        #expect(try store.schemaVersion() == 2)
        #expect(try fixture.frozenRows() == rows)
    }

    @Test
    func `damaged state database keeps a copy, then is retrieved or started empty`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let damagedBytes: Data
        do {
            try fixture.corruptHeader(of: fixture.paths.stateDatabaseURL)
            damagedBytes = try Data(contentsOf: fixture.paths.stateDatabaseURL)
        }

        let manager = await fixture.makeManager()
        try await manager.initialize()
        #expect(manager.recoveryReport.stateRecovered)
        #expect(manager.recoveryReport.indexRecreated == false)
        let kept = fixture.recoveredFiles().filter { $0.hasPrefix("library_state") && $0.hasSuffix(".sqlite") }
        #expect(kept.count == 1)
        if let name = kept.first {
            #expect(try Data(contentsOf: fixture.recoveredDirectory.appendingPathComponent(name)) == damagedBytes)
        }
        // Usable afterwards, and the index was not touched.
        _ = try await manager.send(.createPlaylist(name: "After"))
        #expect(try manager.fetchPlaylists().contains { $0.name == "After" })
        #expect(try manager.allTracks().count == 157)
    }

    /// Retrieval rebuilds the file in place and an empty start deletes it,
    /// so neither may run before the damaged file is kept.
    @Test
    func `a damaged state database whose copy cannot be kept is left as it is`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        try fixture.corruptHeader(of: fixture.paths.stateDatabaseURL)
        let damagedBytes = try Data(contentsOf: fixture.paths.stateDatabaseURL)
        // A Recovered folder that takes no files, as a full disk would.
        let recovered = fixture.recoveredDirectory
        try FileManager.default.createDirectory(at: recovered, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: recovered.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: recovered.path) }
        guard !FileManager.default.isWritableFile(atPath: recovered.path) else {
            return // Running as root: permissions cannot make the copy fail.
        }

        let manager = await fixture.makeManager()
        await #expect(throws: (any Error).self) {
            try await manager.initialize()
        }
        #expect(try Data(contentsOf: fixture.paths.stateDatabaseURL) == damagedBytes)
    }

    @Test
    func `corruption seen at runtime is retrieved on the next launch`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        try fixture.corruptPage(of: fixture.paths.stateDatabaseURL, rootOf: "playlist_entries")

        let marker = DatabaseRecovery.stateCorruptionMarker(paths: fixture.paths)
        do {
            let manager = await fixture.makeManager()
            try await manager.initialize()
            #expect(manager.recoveryReport == .clean)
            #expect(throws: (any Error).self) {
                _ = try manager.fetchPlaylists()
            }
            // WCDB reports the corruption on its own queue.
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            while !FileManager.default.fileExists(atPath: marker.path), clock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(FileManager.default.fileExists(atPath: marker.path))
        }

        let manager = await fixture.makeManager()
        try await manager.initialize()
        #expect(manager.recoveryReport.stateRecovered)
        #expect(FileManager.default.fileExists(atPath: marker.path) == false)
        #expect(fixture.recoveredFiles().contains { $0.hasPrefix("library_state") })
        // Download jobs live in an intact table and come back.
        #expect(try manager.activeDownloads().count == 5)
        _ = try manager.fetchPlaylists()
    }

    @Test
    func `intact state database with a stale marker is left alone`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let marker = DatabaseRecovery.stateCorruptionMarker(paths: fixture.paths)
        try Data().write(to: marker)

        let manager = await fixture.makeManager()
        try await manager.initialize()
        #expect(manager.recoveryReport == .clean)
        #expect(FileManager.default.fileExists(atPath: marker.path) == false)
        #expect(try manager.fetchPlaylists().count == 3)
        #expect(fixture.recoveredFiles().isEmpty)
    }
}
