//
//  DowngradeRoundTripTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing
@preconcurrency import WCDBSwift

/// Going back to the origin/main build and forward again keeps the data
/// and repairs the derived tables.
@Suite(.serialized)
struct DowngradeRoundTripTests {
    private func credits(_ manager: DatabaseManager, _ trackID: String) throws -> [ArtistCredit] {
        try manager.credits(forTrackIDs: [trackID])[trackID] ?? []
    }

    @Test
    func `file written by the real origin/main build after schema 2 is rebuilt, data kept`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v2DowngradedByV1.install(into: fixture.paths)
        let rows = try fixture.frozenRows()
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.trackID, $0) })

        // created_at of the original tracks is what the v1 fixture holds.
        try LibraryFixture.v1.install(into: LibraryPaths(baseDirectory: fixture.rootURL.appendingPathComponent("v1", isDirectory: true)))
        let v1Database = WCDBSwift.Database(at: fixture.rootURL.appendingPathComponent("v1/Database/library_index.sqlite").path)
        let v1Rows: [FrozenV1TrackRow] = try v1Database.getObjects(fromTable: FrozenV1TrackRow.tableName)
        v1Database.close()

        let manager = await fixture.makeManager()
        try await manager.initialize()
        let store = try manager.testIndexStore
        #expect(try store.metaString(BrowseIndexMeta.stateKey) == BrowseIndexMeta.State.pendingFull.rawValue)
        #expect(manager.browseIndexState != .ready)
        #expect(manager.recoveryReport == .clean)

        try await manager.maintainBrowseIndexIfNeeded()
        #expect(manager.browseIndexState == .ready)
        #expect(try fixture.frozenRows() == rows)
        for row in v1Rows {
            guard let current = byID[row.trackID] else {
                continue
            }
            #expect(current.createdAt == row.createdAt, "created_at of \(row.trackID)")
        }

        // Server credits survived the old build's REPLACE of the row.
        let robinson = try credits(manager, "v2-credited")
        #expect(robinson.map(\.name) == ["Paul Simon", "Art Garfunkel"])
        #expect(robinson.allSatisfy { $0.role == .main })
        #expect(byID["v2-credited"]?.title == "Mrs. Robinson (Edited)")

        // The old build's insert, move and deletes all show.
        let added = try credits(manager, "v1-added")
        #expect(added.map(\.role) == [.main, .guest])
        #expect(try manager.album(albumID: "alb-hall") == nil)
        #expect(try manager.artist(key: ArtistIdentity.key(for: "Hall & Oates")) == nil)
        #expect(try manager.album(albumID: "alb-wk")?.trackCount == 3)
        #expect(try manager.album(albumID: "alb-jay")?.trackCount == 3)
        #expect(try manager.credits(forTrackIDs: ["alb-jay-t2"]).isEmpty)

        let snapshot = try BrowseSnapshot(store)
        let rebuilt = try await manager.fullRebuildSnapshot()
        #expect(snapshot.difference(from: rebuilt) == nil)
    }

    @Test
    func `two round trips through an older build keep created_at and server credits`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let original = try fixture.frozenRows()
        let created = Dictionary(uniqueKeysWithValues: original.map { ($0.trackID, $0.createdAt) })

        func launch() async throws -> DatabaseManager {
            let manager = await fixture.makeManager()
            try await manager.initialize()
            try await manager.maintainBrowseIndexIfNeeded()
            return manager
        }

        do {
            let manager = try await launch()
            let sourceURL = try fixture.createIncomingAudioFile()
            _ = try await manager.send(.ingestAudioFile(url: sourceURL, metadata: ImportedTrackMetadata(
                trackID: "credited",
                albumID: "alb-credited",
                title: "Duet",
                artistName: "Alpha & Beta",
                albumTitle: "Duets",
                sourceKind: .downloaded,
                artistCredits: ["Alpha", "Beta"],
            )))
        }

        let simulator = OlderBuildSimulator(url: fixture.paths.indexDatabaseURL)
        for round in 1 ... 2 {
            try simulator.open { database in
                var rows = try simulator.rows(database)
                // REPLACE an edited row (keeps its created_at, as the old
                // ingest does), REPLACE the credited row, delete one, add one.
                if var edited = rows.first(where: { $0.trackID == "alb-ac-t1" }) {
                    edited.title = "Hells Bells (round \(round))"
                    try database.insertOrReplace([edited], intoTable: FrozenV1TrackRow.tableName)
                }
                if var credited = rows.first(where: { $0.trackID == "credited" }) {
                    credited.title = "Duet \(round)"
                    try database.insertOrReplace([credited], intoTable: FrozenV1TrackRow.tableName)
                }
                try database.delete(fromTable: FrozenV1TrackRow.tableName, where: FrozenV1TrackRow.Properties.trackID == "fill-\(round)-1")
                if var added = rows.popLast() {
                    added.trackID = "old-\(round)"
                    added.relativePath = "old/old-\(round).m4a"
                    added.artistName = "Old Round \(round) & Friend"
                    added.createdAt = Date(timeIntervalSince1970: 1_700_000_000 + Double(round))
                    try database.insert([added], intoTable: FrozenV1TrackRow.tableName)
                }
            }

            let manager = try await launch()
            #expect(manager.browseIndexState == .ready)
            let store = try manager.testIndexStore
            let rows = try fixture.frozenRows()
            for row in rows {
                if let date = created[row.trackID] {
                    #expect(row.createdAt == date, "created_at of \(row.trackID) after round \(round)")
                }
            }
            #expect(rows.first { $0.trackID == "alb-ac-t1" }?.title == "Hells Bells (round \(round))")
            #expect(try credits(manager, "credited").map(\.name) == ["Alpha", "Beta"])
            #expect(try manager.credits(forTrackIDs: ["fill-\(round)-1"]).isEmpty)
            #expect(try credits(manager, "old-\(round)").isEmpty == false)
            let snapshot = try BrowseSnapshot(store)
            let rebuilt = try await manager.fullRebuildSnapshot()
            #expect(snapshot.difference(from: rebuilt) == nil)
        }
    }

    @Test
    func `rows an older build inserts get column defaults and are picked up`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        do {
            let manager = await fixture.makeManager()
            try await manager.initialize()
            try await manager.maintainBrowseIndexIfNeeded()
        }

        // Insert through the frozen row type without resetting the stamp,
        // so only the tables can tell.
        let database = WCDBSwift.Database(at: fixture.paths.indexDatabaseURL.path)
        var row = try #require(try database.getObject(fromTable: FrozenV1TrackRow.tableName) as FrozenV1TrackRow?)
        row.trackID = "inserted-by-v1"
        row.relativePath = "x/inserted-by-v1.m4a"
        row.artistName = "Brand New Artist"
        try database.insert([row], intoTable: FrozenV1TrackRow.tableName)
        let defaults: TrackKeysRow? = try database.getObject(
            on: TrackKeysRow.Properties.all,
            fromTable: TrackRow.tableName,
            where: TrackRow.Properties.trackID == "inserted-by-v1",
        )
        database.close()
        #expect(defaults?.keysVersion == 0)
        #expect(defaults?.titleSortKey == "")
        #expect(defaults?.creditFlags == 0)
        #expect(defaults?.artworkCached == false)
        #expect(defaults?.year == nil)

        let manager = await fixture.makeManager()
        try await manager.initialize()
        try await manager.maintainBrowseIndexIfNeeded()
        let artist = try manager.artist(key: ArtistIdentity.key(for: "Brand New Artist"))
        #expect(artist?.songCount == 1)
        let snapshot = try BrowseSnapshot(manager.testIndexStore)
        let rebuilt = try await manager.fullRebuildSnapshot()
        #expect(snapshot.difference(from: rebuilt) == nil)
    }

    @Test
    func `orphaned and missing derived rows are repaired`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let manager = await fixture.makeManager()
        try await manager.initialize()
        try await manager.maintainBrowseIndexIfNeeded()
        let store = try manager.testIndexStore
        let healthy = try BrowseSnapshot(store)

        // Damage the derived tables the way an older build or a lost write
        // would: a track deleted behind their back, an album row and an
        // artist row gone, a credit pointing at nothing.
        try store.database.delete(fromTable: TrackRow.tableName, where: TrackRow.Properties.trackID == "alb-nick-solo-t1")
        try store.database.delete(fromTable: AlbumRow.tableName, where: AlbumRow.Properties.albumID == "alb-white")
        try store.database.delete(fromTable: ArtistRow.tableName, where: ArtistRow.Properties.artistKey == ArtistIdentity.key(for: "The Beatles"))
        try store.database.insert(
            [TrackArtistRow(trackID: "ghost", role: 1, position: 0, artistKey: "ghost", displayName: "Ghost")],
            intoTable: TrackArtistRow.tableName,
        )
        #expect(try store.maintainer.needsRepair())

        try await manager.maintainBrowseIndexIfNeeded()
        let repaired = try BrowseSnapshot(store)
        #expect(repaired.credits.contains { $0.trackID == "ghost" || $0.trackID == "alb-nick-solo-t1" } == false)
        #expect(repaired.albums.contains { $0.albumID == "alb-white" })
        #expect(repaired.artists.contains { $0.artistKey == ArtistIdentity.key(for: "The Beatles") })
        #expect(repaired.artists.contains { $0.artistKey == "ghost" } == false)
        #expect(repaired.keys.count == healthy.keys.count - 1)
        let rebuilt = try await manager.fullRebuildSnapshot()
        #expect(repaired.difference(from: rebuilt) == nil)
    }
}
