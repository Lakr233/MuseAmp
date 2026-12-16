//
//  IndexUpgradeTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing
@preconcurrency import WCDBSwift

/// Upgrades of the real schema 1 file an origin/main build wrote.
@Suite(.serialized)
struct IndexUpgradeTests {
    private func v1Rows(_ fixture: DatabaseIntegrityFixture) throws -> [FrozenV1TrackRow] {
        let database = WCDBSwift.Database(at: fixture.paths.indexDatabaseURL.path)
        defer { database.close() }
        return try database.getObjects(
            fromTable: FrozenV1TrackRow.tableName,
            orderBy: [FrozenV1TrackRow.Properties.trackID.order(.ascending)],
        )
    }

    @Test
    func `upgrade keeps every v1 column, then the background pass equals a full rebuild`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let before = try v1Rows(fixture)
        #expect(before.count == 157)

        let manager = await fixture.makeManager()
        try await manager.initialize()
        #expect(manager.browseIndexState != .ready)
        #expect(manager.recoveryReport == .clean)

        // The old columns are byte-for-byte what the old build wrote,
        // created_at included, before and after the pass.
        let store = try manager.testIndexStore
        let upgraded: [FrozenV1TrackRow] = try store.database.getObjects(
            fromTable: FrozenV1TrackRow.tableName,
            orderBy: [FrozenV1TrackRow.Properties.trackID.order(.ascending)],
        )
        #expect(upgraded == before)
        #expect(try store.metaString("schema_version") == "2")
        #expect(try store.metaString("max_schema_seen") == "2")

        // Lists answer while the index builds, without sections.
        let fallback = try manager.songs(order: .title)
        #expect(fallback.isComplete == false)
        #expect(fallback.rows.count == 157)
        #expect(fallback.sections.isEmpty)

        try await manager.maintainBrowseIndexIfNeeded()
        #expect(manager.browseIndexState == .ready)
        let afterPass: [FrozenV1TrackRow] = try store.database.getObjects(
            fromTable: FrozenV1TrackRow.tableName,
            orderBy: [FrozenV1TrackRow.Properties.trackID.order(.ascending)],
        )
        #expect(afterPass == before)

        let incremental = try BrowseSnapshot(store)
        #expect(incremental.albums.count == Set(before.map(\.albumID)).count)
        #expect(Set(incremental.credits.map(\.trackID)) == Set(before.map(\.trackID)))
        #expect(incremental.keys.allSatisfy { $0.keysVersion == DatabaseFormat.browseIndexVersion })

        let rebuilt = try await manager.fullRebuildSnapshot()
        #expect(incremental.difference(from: rebuilt) == nil)
    }
}
