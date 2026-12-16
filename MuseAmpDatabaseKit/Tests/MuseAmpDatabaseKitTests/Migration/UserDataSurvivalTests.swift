//
//  UserDataSurvivalTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing
@preconcurrency import WCDBSwift

/// The user data nothing can rebuild (likes, playlists, download history in
/// the state file; dates added in the index) through everything the index
/// upgrade can go through on a released build's files, one after another.
@Suite(.serialized)
struct UserDataSurvivalTests {
    /// Every row of every state table, as text, so any change shows.
    private static func stateRows(_ fixture: DatabaseIntegrityFixture) throws -> [String: [String]] {
        let database = WCDBSwift.Database(at: fixture.paths.stateDatabaseURL.path)
        defer { database.close() }
        var tables: [String: [String]] = [:]
        for table in ["state_meta", "download_jobs", "playlists", "playlist_entries"] {
            let rows = try database.getRows(on: Column.all(), fromTable: table)
            tables[table] = rows.map { row in
                row.map { value in
                    value.type == .BLOB ? value.dataValue.base64EncodedString() : "\(value.type):\(value.stringValue)"
                }.joined(separator: "|")
            }.sorted()
        }
        return tables
    }

    /// Liked Songs as the released build stores it: a playlist with the
    /// all-zero ID.
    private static func addLikedSongs(_ fixture: DatabaseIntegrityFixture) throws {
        let database = WCDBSwift.Database(at: fixture.paths.stateDatabaseURL.path)
        defer { database.close() }
        try database.exec(StatementInsert().insert(intoTable: "playlists")
            .columns(Column(named: "playlist_id"), Column(named: "name"), Column(named: "created_at"), Column(named: "updated_at"))
            .values("00000000-0000-0000-0000-000000000000", "Liked Songs", 1_700_000_000.5, 1_700_000_100.25))
        for (index, trackID) in ["alb-ac-t1", "alb-jay-t1"].enumerated() {
            try database.exec(StatementInsert().insert(intoTable: "playlist_entries")
                .columns(
                    Column(named: "entry_id"), Column(named: "playlist_id"), Column(named: "track_id"),
                    Column(named: "title"), Column(named: "artist_name"), Column(named: "position"), Column(named: "created_at"),
                )
                .values("liked-\(index)", "00000000-0000-0000-0000-000000000000", trackID, "Liked \(index)", "Someone", index, 1_700_000_000.0 + Double(index)))
        }
    }

    private func launchAndFinish(_ fixture: DatabaseIntegrityFixture) async throws -> DatabaseManager {
        let manager = await fixture.makeManager()
        try await manager.initialize()
        try await manager.maintainBrowseIndexIfNeeded()
        #expect(manager.browseIndexState == .ready)
        return manager
    }

    @Test
    func `likes, playlists, downloads and dates added survive upgrade, stops, a downgrade and damage`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        try Self.addLikedSongs(fixture)
        let state = try Self.stateRows(fixture)
        #expect(state["playlists"]?.count == 4)
        #expect(state["download_jobs"]?.count == 5)
        let tracks = try fixture.frozenRows()
        let created = Dictionary(uniqueKeysWithValues: tracks.map { ($0.trackID, $0.createdAt) })

        func expectKept(_ step: Comment) throws {
            #expect(try Self.stateRows(fixture) == state, step)
            for row in try fixture.frozenRows() {
                if let date = created[row.trackID] {
                    #expect(row.createdAt == date, "\(step): created_at of \(row.trackID)")
                }
            }
        }

        // The upgrade, killed at three points, then let finish.
        for phase in [BrowseMaintenancePhase.afterBatch(0), .afterCredits, .beforeReady] {
            let manager = await fixture.makeManager()
            manager.browseBatchSize = 40
            try await manager.initialize()
            manager.browseFaultHook = {
                if $0 == phase {
                    throw BrowseResumeTests.Stop()
                }
            }
            await #expect(throws: BrowseResumeTests.Stop.self) {
                try await manager.maintainBrowseIndexIfNeeded()
            }
            try expectKept("stopped at \(phase)")
        }
        _ = try await launchAndFinish(fixture)
        try expectKept("upgraded")

        // Back to the released build, which rewrites an edited row as its
        // ingest does (created_at kept), then forward again.
        try OlderBuildSimulator(url: fixture.paths.indexDatabaseURL).open { database in
            let simulator = OlderBuildSimulator(url: fixture.paths.indexDatabaseURL)
            if var row = try simulator.rows(database).first {
                row.title += " (edited)"
                try database.insertOrReplace([row], intoTable: FrozenV1TrackRow.tableName)
            }
        }
        _ = try await launchAndFinish(fixture)
        try expectKept("after a downgrade and back")

        // The index damaged: set aside and rebuilt from the files. The log
        // is folded into the file first, or its newer pages would hide the
        // damage.
        try await fixture.createAudioFiles(for: fixture.frozenRows())
        let index = WCDBSwift.Database(at: fixture.paths.indexDatabaseURL.path)
        try index.truncateCheckpoint()
        index.close()
        try fixture.corruptPage(of: fixture.paths.indexDatabaseURL, rootOf: IndexStore.metaTableName)
        let recovered = try await launchAndFinish(fixture)
        #expect(recovered.recoveryReport.indexRecreated)
        #expect(try fixture.frozenRows().count == tracks.count)
        try expectKept("after the index was rebuilt")
    }
}
