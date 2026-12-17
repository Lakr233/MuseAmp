//
//  BrowseConsistencyTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing

/// Random adds, edits and deletes through the public commands keep the
/// derived tables equal to a full rebuild.
@Suite(.serialized)
struct BrowseConsistencyTests {
    /// Deterministic, so a failing seed replays.
    struct SplitMix64: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    static let artists = [
        "周杰伦", "周杰倫", "Rihanna", "rihanna", "Eminem feat. Rihanna", "Simon & Garfunkel", "Simon", "Garfunkel",
        "Hall & Oates", "Daft Punk", "The Weeknd ft. Daft Punk", "Ariana Grande & John Legend", "", "Unknown Artist",
        "未知艺人", "五月天,孙燕姿", "五月天", "Beyoncé", "beyonce", "AC/DC", "Nick Cave & The Bad Seeds", "Nick Cave",
        "Filler Artist 1", "Filler Band 1 & Friends", "Various Artists", "ＡＢＣ",
    ]
    static let albums = [
        ("alb-jay", "叶惠美"), ("alb-comp", "Pop Hits"), ("alb-new-1", "Night Drive"), ("alb-new-2", "城市"),
        ("fill-3", "Filler Album 3"), ("alb-va", "Summer Mix"), ("alb-new-3", "Ｗｉｄｅ"), ("unknown", "Imported"),
    ]

    @Test(arguments: [UInt64(1), 7, 42])
    func `random writes keep derived tables equal to a full rebuild`(seed: UInt64) async throws {
        var random = SplitMix64(state: seed)
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let rows = try fixture.frozenRows()
        try await fixture.createAudioFiles(for: rows)

        let manager = await fixture.makeManager()
        try await manager.initialize()
        try await manager.maintainBrowseIndexIfNeeded()

        var trackIDs = rows.map(\.trackID)
        var created: [String: Date] = Dictionary(uniqueKeysWithValues: rows.map { ($0.trackID, $0.createdAt) })
        var nextID = 0

        func metadata(trackID: String) -> ImportedTrackMetadata {
            let album = Self.albums.randomElement(using: &random)!
            let artist = Self.artists.randomElement(using: &random)!
            let albumArtist: String? = Bool.random(using: &random) ? Self.artists.randomElement(using: &random) : nil
            let useCredits = Int.random(in: 0 ..< 5, using: &random) == 0
            return ImportedTrackMetadata(
                trackID: trackID,
                albumID: album.0,
                title: "Song \(Int.random(in: 0 ..< 1000, using: &random))",
                artistName: artist,
                albumTitle: album.1,
                albumArtistName: albumArtist,
                durationSeconds: Double(Int.random(in: 60 ..< 400, using: &random)),
                trackNumber: Bool.random(using: &random) ? Int.random(in: 1 ..< 15, using: &random) : nil,
                discNumber: Bool.random(using: &random) ? 1 : nil,
                releaseDate: Bool.random(using: &random) ? "20\(Int.random(in: 10 ..< 25, using: &random))" : nil,
                sourceKind: .downloaded,
                artistCredits: useCredits ? ["Credit \(Int.random(in: 0 ..< 3, using: &random))", "Credit X"] : nil,
                albumArtistCredits: useCredits && albumArtist != nil ? ["Credit X"] : nil,
            )
        }

        for step in 1 ... 60 {
            switch Int.random(in: 0 ..< 10, using: &random) {
            case 0 ..< 4:
                nextID += 1
                let trackID = "rnd-\(seed)-\(nextID)"
                let url = try fixture.createIncomingAudioFile()
                _ = try await manager.send(.ingestAudioFile(url: url, metadata: metadata(trackID: trackID)))
                trackIDs.append(trackID)
            case 4 ..< 7:
                let trackID = try #require(trackIDs.randomElement(using: &random))
                let url = try fixture.createIncomingAudioFile()
                _ = try await manager.send(.ingestAudioFile(url: url, metadata: metadata(trackID: trackID)))
            case 7 ..< 9:
                let trackID = try #require(trackIDs.randomElement(using: &random))
                _ = try await manager.send(.removeTrack(trackID: trackID))
                trackIDs.removeAll { $0 == trackID }
                created[trackID] = nil
            default:
                let picked = Array(trackIDs.shuffled(using: &random).prefix(3))
                _ = try await manager.send(.removeTracks(trackIDs: picked))
                trackIDs.removeAll { picked.contains($0) }
                for trackID in picked {
                    created[trackID] = nil
                }
            }

            if step.isMultiple(of: 20) {
                // Ambiguous credits are parsed again by the deferred pass.
                try await manager.maintainBrowseIndexIfNeeded()
                let store = try manager.testIndexStore
                let incremental = try BrowseSnapshot(store)
                let rebuilt = try await manager.fullRebuildSnapshot()
                let difference = incremental.difference(from: rebuilt)
                #expect(difference == nil, "seed \(seed) step \(step): \(difference ?? "")")
            }
        }

        // Edits never move created_at.
        for row in try fixture.frozenRows() {
            if let date = created[row.trackID] {
                #expect(row.createdAt == date)
            }
        }
        #expect(try Set(fixture.frozenRows().map(\.trackID)) == Set(trackIDs))
    }
}
