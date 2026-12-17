//
//  PlaylistIncrementalTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing
@preconcurrency import WCDBSwift

/// Deterministic pseudo-random numbers (SplitMix64).
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

private struct PlaylistHarness {
    let fixture: DatabaseIntegrityFixture
    let manager: DatabaseManager
    /// A second handle on the manager's state database, for raw reads.
    let current: WCDBSwift.Database
    let legacy: LegacyPlaylistWriter
    let playlistIDs: [UUID]

    static func make(playlistCount: Int = 2) async throws -> PlaylistHarness {
        let fixture = try DatabaseIntegrityFixture()
        let manager = await fixture.makeManager()
        try await manager.initialize()
        let current = WCDBSwift.Database(at: fixture.paths.stateDatabaseURL.path)
        let legacy = try LegacyPlaylistWriter(
            databaseURL: fixture.rootURL.appendingPathComponent("legacy_state.sqlite", isDirectory: false),
        )
        try WriteFailureInjection.install(in: current)
        try WriteFailureInjection.install(in: legacy.database)
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let playlists = (0 ..< playlistCount).map {
            Playlist(id: UUID(), name: "Playlist \($0)", createdAt: created, updatedAt: created)
        }
        _ = try manager.sendSynchronously(.importLegacyPlaylists(playlists))
        try legacy.importLegacyPlaylists(playlists)
        return PlaylistHarness(
            fixture: fixture,
            manager: manager,
            current: current,
            legacy: legacy,
            playlistIDs: playlists.map(\.id),
        )
    }

    func currentRows() throws -> [StoredEntry] {
        try StoredEntry.all(in: current)
    }

    func legacyRows() throws -> [StoredEntry] {
        try StoredEntry.all(in: legacy.database)
    }
}

@Suite(.serialized)
struct PlaylistIncrementalTests {
    // MARK: - Parity with the original writer

    @Test(arguments: [UInt64(1), 7, 2026])
    func `random edit sequences leave the same rows as the original writer`(seed: UInt64) async throws {
        let harness = try await PlaylistHarness.make()
        defer { try? harness.fixture.cleanup() }
        var random = SeededGenerator(state: seed)
        var nextTrack = 0
        var failuresSeen = 0

        func makeEntry(failing: Bool = false) -> PlaylistEntry {
            nextTrack += 1
            let trackID = failing ? WriteFailureInjection.failingTrackID : "track\(Int.random(in: 0 ..< 40, using: &random))"
            return PlaylistEntry(
                trackID: trackID,
                title: "Title \(nextTrack)",
                artistName: "Artist \(nextTrack % 7)",
                albumID: Bool.random(using: &random) ? "album\(nextTrack % 5)" : nil,
                albumTitle: Bool.random(using: &random) ? "Album \(nextTrack % 5)" : nil,
                artworkURL: Bool.random(using: &random) ? "cover-\(nextTrack)" : nil,
                durationMillis: Int.random(in: 60000 ... 400_000, using: &random),
                trackNumber: Bool.random(using: &random) ? nextTrack % 12 : nil,
                lyrics: Bool.random(using: &random) ? "lyrics \(nextTrack)" : nil,
            )
        }

        for step in 0 ..< 300 {
            let playlistID = harness.playlistIDs[Int.random(in: 0 ..< harness.playlistIDs.count, using: &random)]
            let legacyEntries = try #require(try harness.legacy.fetchPlaylist(id: playlistID)).entries
            let currentEntries = try #require(try harness.manager.fetchPlaylist(id: playlistID)).entries
            let count = legacyEntries.count
            let before = try harness.legacyRows()
            let injectFailure = Int.random(in: 0 ..< 10, using: &random) == 0

            var currentError: Error?
            var legacyError: Error?
            func run(current: () throws -> Void, legacy: () throws -> Void) {
                do { try current() } catch { currentError = error }
                do { try legacy() } catch { legacyError = error }
            }

            let operation = Int.random(in: 0 ..< 100, using: &random)
            switch operation {
            case 0 ..< 25:
                let entry = makeEntry()
                run {
                    _ = try harness.manager.sendSynchronously(.addPlaylistEntry(entry, playlistID: playlistID))
                } legacy: {
                    try harness.legacy.addPlaylistEntry(entry, playlistID: playlistID)
                }
            case 25 ..< 35:
                var entries = (0 ..< Int.random(in: 1 ... 4, using: &random)).map { _ in makeEntry() }
                if injectFailure {
                    entries.insert(makeEntry(failing: true), at: entries.count / 2 + 1)
                }
                let legacyPlaylist = try #require(try harness.legacy.fetchPlaylist(id: playlistID))
                run {
                    _ = try harness.manager.sendSynchronously(.addPlaylistEntries(entries, playlistID: playlistID))
                } legacy: {
                    // The original batch append: one destructive replace.
                    var appended = legacyPlaylist
                    appended.entries += entries
                    try harness.legacy.importLegacyPlaylists([appended])
                }
            case 35 ..< 50:
                let index = Int.random(in: -1 ... count, using: &random)
                run {
                    _ = try harness.manager.sendSynchronously(.removePlaylistEntry(index: index, playlistID: playlistID))
                } legacy: {
                    try harness.legacy.removePlaylistEntry(index: index, playlistID: playlistID)
                }
            case 50 ..< 60:
                var ids = Set(currentEntries.shuffled(using: &random).prefix(Int.random(in: 1 ... 3, using: &random)).map(\.entryID))
                ids.insert("not-in-playlist")
                run {
                    _ = try harness.manager.sendSynchronously(.removePlaylistEntries(entryIDs: ids, playlistID: playlistID))
                } legacy: {
                    let indexes = legacyEntries.indices.filter { ids.contains(legacyEntries[$0].entryID) }
                    for index in indexes.reversed() {
                        try harness.legacy.removePlaylistEntry(index: index, playlistID: playlistID)
                    }
                }
            case 60 ..< 75:
                let from = Int.random(in: -1 ... count, using: &random)
                let to = Int.random(in: -1 ... count + 1, using: &random)
                run {
                    _ = try harness.manager.sendSynchronously(.movePlaylistEntry(playlistID: playlistID, from: from, to: to))
                } legacy: {
                    try harness.legacy.movePlaylistEntry(playlistID: playlistID, from: from, to: to)
                }
            case 75 ..< 85:
                guard let moving = currentEntries.randomElement(using: &random) else {
                    continue
                }
                let toIndex = Int.random(in: -2 ... count + 2, using: &random)
                run {
                    _ = try harness.manager.sendSynchronously(.movePlaylistEntryByID(entryID: moving.entryID, toIndex: toIndex, playlistID: playlistID))
                } legacy: {
                    let from = try #require(legacyEntries.firstIndex { $0.entryID == moving.entryID })
                    try harness.legacy.movePlaylistEntry(playlistID: playlistID, from: from, to: max(0, min(toIndex, count - 1)))
                }
            default:
                // A refresh, merge or dedupe: keep most entries in a new
                // order, edit some, add a few. Each side starts from what its
                // own reader returns (the new reader has no lyrics).
                let keptIDs = currentEntries.map(\.entryID).filter { _ in Int.random(in: 0 ..< 10, using: &random) < 8 }
                    .shuffled(using: &random)
                var edits: [String: (title: String, artworkURL: String?, trackID: String?)] = [:]
                for entryID in keptIDs where Int.random(in: 0 ..< 4, using: &random) == 0 {
                    let breaksTrack = injectFailure && edits.isEmpty
                    edits[entryID] = ("Edited \(step)", Bool.random(using: &random) ? "cover-edit-\(step)" : nil, breaksTrack ? WriteFailureInjection.failingTrackID : nil)
                }
                var inserted = (0 ..< Int.random(in: 0 ... 2, using: &random)).map { _ in makeEntry() }
                if injectFailure, edits.isEmpty {
                    inserted.append(makeEntry(failing: true))
                }
                func rebuilt(from entries: [PlaylistEntry]) -> [PlaylistEntry] {
                    let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.entryID, $0) })
                    var result: [PlaylistEntry] = keptIDs.compactMap { entryID in
                        guard let entry = byID[entryID] else { return nil }
                        guard let edit = edits[entryID] else { return entry }
                        return PlaylistEntry(
                            entryID: entry.entryID,
                            trackID: edit.trackID ?? entry.trackID,
                            title: edit.title,
                            artistName: entry.artistName,
                            albumID: entry.albumID,
                            albumTitle: entry.albumTitle,
                            artworkURL: edit.artworkURL,
                            durationMillis: entry.durationMillis,
                            trackNumber: entry.trackNumber,
                            lyrics: entry.lyrics,
                        )
                    }
                    let insertAt = result.isEmpty ? 0 : Int.random(in: 0 ... result.count, using: &random)
                    result.insert(contentsOf: inserted, at: insertAt)
                    return result
                }
                var replayRandom = random
                let currentList = rebuilt(from: currentEntries)
                random = replayRandom
                let legacyList = rebuilt(from: legacyEntries)
                replayRandom = random
                let legacyPlaylist = try #require(try harness.legacy.fetchPlaylist(id: playlistID))
                run {
                    _ = try harness.manager.sendSynchronously(.replacePlaylistEntries(currentList, playlistID: playlistID))
                } legacy: {
                    var replaced = legacyPlaylist
                    replaced.entries = legacyList
                    try harness.legacy.importLegacyPlaylists([replaced])
                }
            }

            #expect((currentError == nil) == (legacyError == nil), "step \(step): current=\(String(describing: currentError)) legacy=\(String(describing: legacyError))")
            if currentError != nil {
                failuresSeen += 1
                #expect(try harness.legacyRows() == before, "step \(step): a failed write changed the legacy rows")
            }
            let currentRows = try harness.currentRows()
            let legacyRows = try harness.legacyRows()
            #expect(currentRows == legacyRows, "step \(step), operation \(operation)")
            if currentRows != legacyRows {
                return
            }
            for id in harness.playlistIDs {
                let positions = currentRows.filter { $0.playlistID == id.uuidString }.map(\.position)
                #expect(positions == Array(0 ..< positions.count), "step \(step): positions \(positions)")
                let read = try #require(try harness.manager.fetchPlaylist(id: id)).entries
                let legacyRead = try #require(try harness.legacy.fetchPlaylist(id: id)).entries
                #expect(read == legacyRead.map(\.withoutLyrics), "step \(step): reader")
                #expect(read.allSatisfy { $0.lyrics == nil })
            }
        }
        #expect(failuresSeen > 0, "the sequence never exercised a failing write")
    }

    // MARK: - Failure half way

    @Test
    func `a write that fails half way leaves every row as it was`() async throws {
        let harness = try await PlaylistHarness.make(playlistCount: 1)
        defer { try? harness.fixture.cleanup() }
        let playlistID = harness.playlistIDs[0]
        let entries = (0 ..< 6).map {
            PlaylistEntry(trackID: "t\($0)", title: "T\($0)", artistName: "A", lyrics: "stored \($0)")
        }
        _ = try harness.manager.sendSynchronously(.addPlaylistEntries(entries, playlistID: playlistID))
        let before = try harness.currentRows()
        let failing = PlaylistEntry(trackID: WriteFailureInjection.failingTrackID, title: "Boom", artistName: "A")
        let extra = PlaylistEntry(trackID: "late", title: "Late", artistName: "A")

        // Batch append: two rows insert, the third aborts.
        #expect(throws: (any Error).self) {
            _ = try harness.manager.sendSynchronously(.addPlaylistEntries([extra, extra.renewed, failing, extra.renewed], playlistID: playlistID))
        }
        #expect(try harness.currentRows() == before)

        // Replace: rows are updated, deleted and inserted, then one update aborts.
        var reordered = try #require(try harness.manager.fetchPlaylist(id: playlistID)).entries.reversed().map(\.self)
        reordered.removeLast()
        reordered.insert(extra, at: 1)
        reordered[4] = PlaylistEntry(entryID: reordered[4].entryID, trackID: WriteFailureInjection.failingTrackID, title: "Boom", artistName: "A")
        #expect(throws: (any Error).self) {
            _ = try harness.manager.sendSynchronously(.replacePlaylistEntries(reordered, playlistID: playlistID))
        }
        #expect(try harness.currentRows() == before)
        #expect(try harness.manager.fetchPlaylist(id: playlistID)?.entries.map(\.trackID) == entries.map(\.trackID))
    }

    // MARK: - Entry IDs, missing playlists, lyrics, positions

    @Test
    func `entry IDs that belong to another playlist are never taken over`() async throws {
        let harness = try await PlaylistHarness.make()
        defer { try? harness.fixture.cleanup() }
        let first = harness.playlistIDs[0]
        let second = harness.playlistIDs[1]
        let shared = PlaylistEntry(entryID: "shared-entry", trackID: "a", title: "A", artistName: "X")
        _ = try harness.manager.sendSynchronously(.addPlaylistEntry(shared, playlistID: first))
        let firstRowsBefore = try harness.currentRows().filter { $0.playlistID == first.uuidString }

        let impostor = PlaylistEntry(entryID: "shared-entry", trackID: "b", title: "B", artistName: "Y")
        _ = try harness.manager.sendSynchronously(.replacePlaylistEntries([impostor, impostor], playlistID: second))
        _ = try harness.manager.sendSynchronously(.addPlaylistEntries([impostor], playlistID: second))
        _ = try harness.manager.sendSynchronously(.addPlaylistEntry(impostor, playlistID: second))

        #expect(try harness.currentRows().filter { $0.playlistID == first.uuidString } == firstRowsBefore)
        let secondEntries = try #require(try harness.manager.fetchPlaylist(id: second)).entries
        #expect(secondEntries.map(\.trackID) == ["b", "b", "b", "b"])
        #expect(Set(secondEntries.map(\.entryID)).count == 4)
        #expect(!secondEntries.contains { $0.entryID == "shared-entry" })

        // Within one playlist, a replace keeps the IDs it already holds.
        let kept = secondEntries.reversed().map(\.self)
        _ = try harness.manager.sendSynchronously(.replacePlaylistEntries(kept, playlistID: second))
        #expect(try harness.manager.fetchPlaylist(id: second)?.entries.map(\.entryID) == kept.map(\.entryID))
    }

    @Test
    func `entry writes to a missing playlist throw and write nothing`() async throws {
        let harness = try await PlaylistHarness.make(playlistCount: 1)
        defer { try? harness.fixture.cleanup() }
        let missing = UUID()
        let entry = PlaylistEntry(trackID: "t", title: "T", artistName: "A")

        #expect(throws: PlaylistWriteError.playlistNotFound(missing)) {
            _ = try harness.manager.sendSynchronously(.addPlaylistEntry(entry, playlistID: missing))
        }
        #expect(throws: PlaylistWriteError.playlistNotFound(missing)) {
            _ = try harness.manager.sendSynchronously(.addPlaylistEntries([entry], playlistID: missing))
        }
        #expect(throws: PlaylistWriteError.playlistNotFound(missing)) {
            _ = try harness.manager.sendSynchronously(.replacePlaylistEntries([entry], playlistID: missing))
        }
        #expect(throws: PlaylistWriteError.playlistNotFound(missing)) {
            _ = try harness.manager.sendSynchronously(.insertPlaylistEntries([entry], at: 0, playlistID: missing))
        }
        #expect(try harness.currentRows().isEmpty)
    }

    @Test
    func `inserted entries go at the index, under new IDs, and the rest move down`() async throws {
        let harness = try await PlaylistHarness.make(playlistCount: 1)
        defer { try? harness.fixture.cleanup() }
        let playlistID = harness.playlistIDs[0]
        let entries = (0 ..< 3).map { PlaylistEntry(entryID: "e\($0)", trackID: "t\($0)", title: "T\($0)", artistName: "A") }
        _ = try harness.manager.sendSynchronously(.addPlaylistEntries(entries, playlistID: playlistID))

        // The same song twice, one of them under an ID the playlist holds:
        // both are added, each a new row.
        let again = entries[2]
        _ = try harness.manager.sendSynchronously(.insertPlaylistEntries([again, again], at: 1, playlistID: playlistID))

        var rows = try harness.currentRows()
        #expect(rows.map(\.trackID) == ["t0", "t2", "t2", "t1", "t2"])
        #expect(rows.map(\.position) == [0, 1, 2, 3, 4])
        #expect(Set(rows.map(\.entryID)).count == 5)
        #expect(rows[0].entryID == "e0")
        #expect(rows[3].entryID == "e1")
        #expect(rows[4].entryID == "e2")

        // Out of range: past the end appends, below zero goes first.
        let late = PlaylistEntry(entryID: "late", trackID: "t9", title: "T9", artistName: "A")
        let early = PlaylistEntry(entryID: "early", trackID: "t8", title: "T8", artistName: "A")
        _ = try harness.manager.sendSynchronously(.insertPlaylistEntries([late], at: 99, playlistID: playlistID))
        _ = try harness.manager.sendSynchronously(.insertPlaylistEntries([early], at: -3, playlistID: playlistID))
        rows = try harness.currentRows()
        #expect(rows.map(\.trackID) == ["t8", "t0", "t2", "t2", "t1", "t2", "t9"])
        #expect(rows.map(\.position) == Array(0 ..< 7))
        #expect(try harness.manager.fetchPlaylist(id: playlistID)?.entries.map(\.trackID) == rows.map(\.trackID))
    }

    @Test
    func `stored entry lyrics stay on disk and are never read`() async throws {
        let harness = try await PlaylistHarness.make(playlistCount: 1)
        defer { try? harness.fixture.cleanup() }
        let playlistID = harness.playlistIDs[0]
        let entries = (0 ..< 5).map {
            PlaylistEntry(entryID: "e\($0)", trackID: "t\($0)", title: "T\($0)", artistName: "A", lyrics: "lyrics \($0)")
        }
        let playlist = try #require(try harness.manager.fetchPlaylist(id: playlistID))
        _ = try harness.manager.sendSynchronously(.importLegacyPlaylists([Playlist(
            id: playlistID,
            name: playlist.name,
            entries: entries,
        )]))

        _ = try harness.manager.sendSynchronously(.addPlaylistEntry(PlaylistEntry(trackID: "n", title: "N", artistName: "A"), playlistID: playlistID))
        _ = try harness.manager.sendSynchronously(.movePlaylistEntry(playlistID: playlistID, from: 0, to: 4))
        _ = try harness.manager.sendSynchronously(.removePlaylistEntries(entryIDs: ["e2"], playlistID: playlistID))
        _ = try harness.manager.sendSynchronously(.updateEntryLyrics(lyrics: "replaced", trackID: "t1", playlistID: playlistID))
        var read = try #require(try harness.manager.fetchPlaylist(id: playlistID)).entries
        #expect(read.allSatisfy { $0.lyrics == nil })
        read[0] = PlaylistEntry(entryID: read[0].entryID, trackID: read[0].trackID, title: "Refreshed", artistName: "A")
        _ = try harness.manager.sendSynchronously(.replacePlaylistEntries(read, playlistID: playlistID))

        let lyricsByEntry = try Dictionary(uniqueKeysWithValues: harness.currentRows().map { ($0.entryID, $0.lyrics) })
        #expect(lyricsByEntry["e0"] == "lyrics 0")
        #expect(lyricsByEntry["e1"] == "lyrics 1")
        #expect(lyricsByEntry["e2"] == nil)
        #expect(lyricsByEntry["e3"] == "lyrics 3")
        #expect(lyricsByEntry["e4"] == "lyrics 4")
        #expect(try harness.manager.fetchPlaylists().flatMap(\.entries).allSatisfy { $0.lyrics == nil })
    }

    @Test
    func `positions left with gaps by another writer are renumbered in order`() async throws {
        let harness = try await PlaylistHarness.make(playlistCount: 1)
        defer { try? harness.fixture.cleanup() }
        let playlistID = harness.playlistIDs[0]
        let entries = (0 ..< 4).map { PlaylistEntry(entryID: "e\($0)", trackID: "t\($0)", title: "T\($0)", artistName: "A") }
        _ = try harness.manager.sendSynchronously(.addPlaylistEntries(entries, playlistID: playlistID))
        for (entryID, position) in [("e0", 3), ("e1", 10), ("e2", 10), ("e3", 40)] {
            try harness.current.update(
                table: PlaylistEntryRow.tableName,
                on: PlaylistEntryRow.Properties.position,
                with: [position],
                where: PlaylistEntryRow.Properties.entryID == entryID,
            )
        }

        _ = try harness.manager.sendSynchronously(.removePlaylistEntry(index: 1, playlistID: playlistID))

        let rows = try harness.currentRows()
        #expect(rows.map(\.entryID) == ["e0", "e2", "e3"])
        #expect(rows.map(\.position) == [0, 1, 2])
    }

    @Test
    func `playlist list reads group entries in one pass`() async throws {
        let harness = try await PlaylistHarness.make(playlistCount: 3)
        defer { try? harness.fixture.cleanup() }
        for (offset, id) in harness.playlistIDs.enumerated() {
            let entries = (0 ..< offset + 2).map { PlaylistEntry(trackID: "\(offset)-\($0)", title: "T", artistName: "A") }
            _ = try harness.manager.sendSynchronously(.addPlaylistEntries(entries, playlistID: id))
        }
        let all = try harness.manager.fetchPlaylists()
        #expect(all.count == 3)
        for playlist in all {
            #expect(try playlist == harness.manager.fetchPlaylist(id: playlist.id))
        }
        #expect(all.map(\.updatedAt) == all.map(\.updatedAt).sorted(by: >))

        // Column-level playlist edits, clearing the cover included.
        let id = harness.playlistIDs[0]
        _ = try harness.manager.sendSynchronously(.updatePlaylistCover(id: id, imageData: Data([1, 2, 3])))
        _ = try harness.manager.sendSynchronously(.renamePlaylist(id: id, name: "Renamed"))
        #expect(try harness.manager.fetchPlaylist(id: id)?.coverImageData == Data([1, 2, 3]))
        _ = try harness.manager.sendSynchronously(.updatePlaylistCover(id: id, imageData: nil))
        let edited = try #require(try harness.manager.fetchPlaylist(id: id))
        #expect(edited.coverImageData == nil)
        #expect(edited.name == "Renamed")
        #expect(edited.entries.count == 2)
    }
}

private extension PlaylistEntry {
    var withoutLyrics: PlaylistEntry {
        PlaylistEntry(
            entryID: entryID,
            trackID: trackID,
            title: title,
            artistName: artistName,
            albumID: albumID,
            albumTitle: albumTitle,
            artworkURL: artworkURL,
            durationMillis: durationMillis,
            trackNumber: trackNumber,
        )
    }

    /// The same song under a new entry ID.
    var renewed: PlaylistEntry {
        PlaylistEntry(trackID: trackID, title: title, artistName: artistName)
    }
}
