//
//  LibraryChangeCoalescingTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing

@MainActor
private final class ProgressModel {
    var reported: [Int] = []

    func report(_ value: Int) {
        reported.append(value)
    }
}

@Suite(.serialized)
struct LibraryChangeCoalescingTests {
    @Test
    func `500 ingests inside a change batch arrive as one batch`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = await fixture.makeManager(
            changeCoalescer: LibraryChangeCoalescer(quietDelay: .milliseconds(250), holdLimit: .seconds(120)),
        )
        try await manager.initialize()
        let recorder = ChangeRecorder(manager)

        try await manager.withChangeBatch {
            for index in 0 ..< 500 {
                try await fixture.ingest(trackID: "t\(index)", albumID: "album\(index % 25)", into: manager)
            }
        }

        let changes = await recorder.waitForChanges(count: 1)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(recorder.changes.count == 1)
        let change = try #require(changes.first)
        #expect(change.insertedTrackIDs.count == 500)
        #expect(change.updatedTrackIDs.isEmpty)
        #expect(change.albumIDs.count == 25)
        #expect(change.touchesTracks)
        #expect(change.generation == manager.changeGeneration)
        // The raw stream still reports every write.
        let rawTrackEvents = recorder.events.filter {
            if case .tracksChanged = $0 {
                return true
            }
            return false
        }
        #expect(rawTrackEvents.count == 500)
    }

    @Test
    func `ingests without a batch are coalesced at the source`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = await fixture.makeManager()
        try await manager.initialize()
        let recorder = ChangeRecorder(manager)

        let clock = ContinuousClock()
        let start = clock.now
        for index in 0 ..< 500 {
            try await fixture.ingest(trackID: "t\(index)", albumID: "album", into: manager)
        }
        let elapsed = clock.now - start
        try? await Task.sleep(for: .milliseconds(600))

        let changes = recorder.changes
        let merged = recorder.merged
        #expect(merged.insertedTrackIDs.count == 500)
        // At most one batch per 250 ms window, plus the trailing one.
        let windows = Int(elapsed / .milliseconds(250)) + 2
        #expect(changes.count <= windows)
        #expect(changes.count < 100)
    }

    @Test
    func `batch commands deliver when they end and single writes wait`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = await fixture.makeManager(
            changeCoalescer: LibraryChangeCoalescer(quietDelay: .seconds(60), holdLimit: .seconds(120)),
        )
        try await manager.initialize()
        let recorder = ChangeRecorder(manager)

        for index in 0 ..< 3 {
            try await fixture.ingest(trackID: "t\(index)", albumID: "album", into: manager)
        }
        _ = try manager.sendSynchronously(.removeTrack(trackID: "t2"))
        try? await Task.sleep(for: .milliseconds(300))
        #expect(recorder.changes.isEmpty)

        _ = try manager.sendSynchronously(.removeTracks(trackIDs: ["t0", "missing"]))
        let afterRemove = await recorder.waitForChanges(count: 1)
        #expect(afterRemove.count == 1)
        let change = try #require(afterRemove.first)
        // t0 and t2 were inserted and deleted inside one batch.
        #expect(change.insertedTrackIDs == ["t1"])
        #expect(change.deletedTrackIDs == ["t0", "t2"])
        #expect(change.albumIDs == ["album"])
        #expect(try manager.trackCount() == 1)

        let playlist = try manager.makeTestPlaylist(named: "P")
        let entries = (0 ..< 3).map { PlaylistEntry(trackID: "e\($0)", title: "E\($0)", artistName: "A") }
        _ = try manager.sendSynchronously(.addPlaylistEntries(entries, playlistID: playlist.id))
        let afterAdd = await recorder.waitForChanges(count: 2)
        #expect(afterAdd.count == 2)
        #expect(afterAdd.last?.playlistIDs == [playlist.id])

        _ = try manager.sendSynchronously(.replacePlaylistEntries(Array(entries.prefix(1)), playlistID: playlist.id))
        #expect(await recorder.waitForChanges(count: 3).count == 3)

        _ = try manager.sendSynchronously(.deletePlaylists(ids: [playlist.id]))
        #expect(await recorder.waitForChanges(count: 4).count == 4)

        _ = try await manager.send(.rebuildIndex(pruneInvalidFiles: false))
        let afterRebuild = await recorder.waitForChanges(count: 5)
        #expect(afterRebuild.count == 5)
        #expect(afterRebuild.last?.isFullReload == true)
    }

    @Test
    func `change batches nest and deliver when the outermost one ends`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = await fixture.makeManager(
            changeCoalescer: LibraryChangeCoalescer(quietDelay: .milliseconds(10), holdLimit: .seconds(120)),
        )
        try await manager.initialize()
        let recorder = ChangeRecorder(manager)

        try await manager.withChangeBatch {
            try await manager.withChangeBatch {
                _ = try manager.sendSynchronously(.createPlaylist(name: "Inner"))
                // A batch command inside a batch is held too.
                _ = try manager.sendSynchronously(.deletePlaylists(ids: [UUID()]))
            }
            try? await Task.sleep(for: .milliseconds(200))
            #expect(recorder.changes.isEmpty)
            _ = try manager.sendSynchronously(.createPlaylist(name: "Outer"))
        }

        let changes = await recorder.waitForChanges(count: 1)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(changes.count == 1)
        #expect(recorder.changes.count == 1)
        #expect(changes.first?.playlistIDs.count == 3)
    }

    @Test
    func `a long batch still delivers after the hold limit`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = await fixture.makeManager(
            changeCoalescer: LibraryChangeCoalescer(quietDelay: .milliseconds(10), holdLimit: .milliseconds(150)),
        )
        try await manager.initialize()
        let recorder = ChangeRecorder(manager)

        try await manager.withChangeBatch {
            _ = try manager.sendSynchronously(.createPlaylist(name: "First"))
            let delivered = await recorder.waitForChanges(count: 1, timeout: .seconds(3))
            #expect(delivered.count == 1)
            _ = try manager.sendSynchronously(.createPlaylist(name: "Second"))
        }
        #expect(await recorder.waitForChanges(count: 2).count == 2)
    }

    @MainActor
    @Test
    func `withChangeBatch runs main actor work in the caller's isolation`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = await fixture.makeManager(
            changeCoalescer: LibraryChangeCoalescer(quietDelay: .milliseconds(10), holdLimit: .seconds(120)),
        )
        try await manager.initialize()
        let recorder = ChangeRecorder(manager)
        let model = ProgressModel()
        var localProgress: [Int] = []

        // The body mutates main-actor state and a non-Sendable local, and
        // awaits: this compiles only because the body runs in the caller's
        // isolation instead of a @Sendable closure.
        let count = try await manager.withChangeBatch {
            for index in 0 ..< 3 {
                _ = try manager.sendSynchronously(.createPlaylist(name: "P\(index)"))
                localProgress.append(index)
                model.report(index)
                await Task.yield()
            }
            return localProgress.count
        }

        #expect(count == 3)
        #expect(model.reported == [0, 1, 2])
        let changes = await recorder.waitForChanges(count: 1)
        #expect(changes.count == 1)
        #expect(changes.first?.playlistIDs.count == 3)
    }

    @Test
    func `re-ingesting under another album reports an update and both albums`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = await fixture.makeManager(
            changeCoalescer: LibraryChangeCoalescer(quietDelay: .milliseconds(10), holdLimit: .seconds(120)),
        )
        try await manager.initialize()
        try await fixture.ingest(trackID: "t1", albumID: "albumA", into: manager)
        // Let the first ingest's batch go out before recording.
        try? await Task.sleep(for: .milliseconds(200))
        let recorder = ChangeRecorder(manager)

        try await fixture.ingest(trackID: "t1", albumID: "albumB", into: manager)

        let changes = await recorder.waitForChanges(count: 1)
        let change = try #require(changes.last)
        #expect(change.insertedTrackIDs.isEmpty)
        #expect(change.updatedTrackIDs == ["t1"])
        #expect(change.albumIDs == ["albumA", "albumB"])
    }

    @Test
    func `lyrics cache writes are reported`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = await fixture.makeManager(
            changeCoalescer: LibraryChangeCoalescer(quietDelay: .milliseconds(10), holdLimit: .seconds(120)),
        )
        try await manager.initialize()
        let recorder = ChangeRecorder(manager)

        try manager.lyricsCacheStore.saveLyrics("[00:01.00]line", for: "lyric-track")
        let saved = await recorder.waitForChanges(count: 1)
        #expect(saved.last?.lyricsTrackIDs == ["lyric-track"])
        #expect(saved.last?.touchesTracks == false)

        try manager.lyricsCacheStore.removeLyrics(for: "lyric-track")
        // Removing a file that is not there reports nothing.
        try manager.lyricsCacheStore.removeLyrics(for: "never-cached")
        let removed = await recorder.waitForChanges(count: 2)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(removed.count == 2)
        #expect(recorder.changes.count == 2)
        #expect(removed.last?.lyricsTrackIDs == ["lyric-track"])
        #expect(recorder.events.filter { $0 == .lyricsCacheChanged(trackIDs: ["lyric-track"]) }.count == 2)
    }

    @Test
    func `pending batches keep the track sets disjoint`() {
        var pending = LibraryChange.Pending()
        pending.insertTracks(["a", "b"])
        pending.deleteTracks(["a"])
        pending.updateTracks(["b", "c"])
        pending.deleteTracks(["d"])
        pending.insertTracks(["d"])

        #expect(pending.insertedTrackIDs == ["b"])
        #expect(pending.updatedTrackIDs == ["c", "d"])
        #expect(pending.deletedTrackIDs == ["a"])
        let change = pending.makeChange(generation: 7)
        #expect(change.changedTrackIDs == ["a", "b", "c", "d"])
        #expect(change.generation == 7)
    }
}
