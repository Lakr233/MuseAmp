//
//  BrowseResumeTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing
@preconcurrency import WCDBSwift

/// The upgrade stopped at every step (as a kill would), then resumed by a
/// new launch, ends where an uninterrupted upgrade ends.
@Suite(.serialized)
struct BrowseResumeTests {
    struct Stop: Error {}

    /// 157 rows in batches of 40: batches 0 to 3.
    static let upgradePhases: [BrowseMaintenancePhase] = [
        .afterBatch(0), .afterBatch(1), .afterBatch(3), .afterCredits, .afterAggregates, .beforeReady,
    ]

    private func launch(_ fixture: DatabaseIntegrityFixture) async throws -> DatabaseManager {
        let manager = await fixture.makeManager()
        manager.browseBatchSize = 40
        try await manager.initialize()
        return manager
    }

    private func stop(_ manager: DatabaseManager, at phase: BrowseMaintenancePhase) async {
        manager.browseFaultHook = { current in
            if current == phase {
                throw Stop()
            }
        }
        await #expect(throws: Stop.self) {
            try await manager.maintainBrowseIndexIfNeeded()
        }
        manager.browseFaultHook = nil
    }

    private func expectResumedEqualsRebuild(_ fixture: DatabaseIntegrityFixture, v1Rows: [FrozenV1TrackRow]) async throws {
        let manager = try await launch(fixture)
        try await manager.maintainBrowseIndexIfNeeded()
        #expect(manager.browseIndexState == .ready)
        let resumed = try BrowseSnapshot(manager.testIndexStore)
        #expect(resumed.keys.allSatisfy { $0.keysVersion == DatabaseFormat.browseIndexVersion })
        let rebuilt = try await manager.fullRebuildSnapshot()
        #expect(resumed.difference(from: rebuilt) == nil)
        #expect(try fixture.frozenRows() == v1Rows)
    }

    @Test(arguments: upgradePhases)
    func `upgrade stopped at a phase resumes to a full rebuild`(phase: BrowseMaintenancePhase) async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let v1Rows = try fixture.frozenRows()

        do {
            let manager = try await launch(fixture)
            await stop(manager, at: phase)
            #expect(manager.browseIndexState != .ready)
        }
        // A kill before ready leaves the state unready for the next launch.
        let store = try IndexStore(databaseURL: fixture.paths.indexDatabaseURL, logger: DatabaseLogger(sink: nil), artworkFileExists: { _ in false })
        #expect(try store.metaString(BrowseIndexMeta.stateKey) != BrowseIndexMeta.State.ready.rawValue)
        try await expectResumedEqualsRebuild(fixture, v1Rows: v1Rows)
    }

    @Test
    func `stopped twice in a row still converges`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let v1Rows = try fixture.frozenRows()
        try await stop(launch(fixture), at: .afterBatch(1))
        try await stop(launch(fixture), at: .afterCredits)
        try await expectResumedEqualsRebuild(fixture, v1Rows: v1Rows)
    }

    @Test
    func `columns added but stamp not written resumes the schema step`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let v1Rows = try fixture.frozenRows()

        // Opening adds the new tables and columns; a kill before the
        // schema step leaves stamp 1.
        do {
            let store = try IndexStore(databaseURL: fixture.paths.indexDatabaseURL, logger: DatabaseLogger(sink: nil), artworkFileExists: { _ in false })
            #expect(store.browseEnabled)
            #expect(try store.schemaVersion() == 1)
        }
        try await expectResumedEqualsRebuild(fixture, v1Rows: v1Rows)
    }

    @Test(arguments: [BrowseMaintenancePhase.afterReset, .afterBatch(0), .afterAggregates])
    func `downgraded file stopped during its reset resumes`(phase: BrowseMaintenancePhase) async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v2DowngradedByV1.install(into: fixture.paths)
        let rows = try fixture.frozenRows()
        try await stop(launch(fixture), at: phase)
        try await expectResumedEqualsRebuild(fixture, v1Rows: rows)
    }
}
