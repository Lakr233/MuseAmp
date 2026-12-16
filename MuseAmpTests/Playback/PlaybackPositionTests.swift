import Combine
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import MuseAmpPlayerKit
import Testing
import UIKit

/// The position every interface shows, at the moments when the player sends
/// no time updates: paused, restored, and during a seek.
@Suite(.serialized)
@MainActor
struct PlaybackPositionTests {
    @Test
    func `a subscriber that arrives while paused gets the current position`() async throws {
        let harness = try await PlaybackHarness.playing()
        harness.tick(to: 42)
        harness.controller.pause()

        var received: [TimeInterval] = []
        let cancellable = harness.controller.playbackTimeSubject.sink { received.append($0.currentTime) }

        #expect(received == [42])
        withExtendedLifetime(cancellable) {}
    }

    @Test
    func `returning to the app while paused publishes the position reached in the background`() async throws {
        let harness = try await PlaybackHarness.playing()
        harness.tick(to: 10)
        harness.controller.setUIPublishingSuspended(true)
        harness.engine.seconds = 95
        harness.controller.pause()
        #expect(harness.controller.playbackTimeSubject.value.currentTime == 10)

        harness.controller.setUIPublishingSuspended(false)

        #expect(harness.controller.playbackTimeSubject.value.currentTime == 95)
        #expect(harness.controller.snapshot.currentTime == 95)
    }

    @Test
    func `a restored session publishes the saved position and the track's duration`() async throws {
        let harness = try await PlaybackHarness.playing()
        harness.engine.seconds = 73
        harness.controller.persistPlaybackState()

        let relaunched = try PlaybackHarness(relaunching: harness)
        relaunched.controller.setUIPublishingSuspended(false)
        let restored = await relaunched.controller.restorePersistedPlaybackIfNeeded()

        try #require(restored)
        let time = relaunched.controller.playbackTimeSubject.value
        #expect(time.currentTime == 73)
        #expect(time.duration == PlaybackHarness.trackDuration)
    }

    @Test
    func `late ticks during a seek do not move the position back`() async throws {
        let harness = try await PlaybackHarness.playing()
        harness.tick(to: 10)
        harness.engine.holdsSeeks = true

        harness.controller.seek(to: 100)
        #expect(harness.controller.playbackTimeSubject.value.currentTime == 100)
        try await waitUntil(harness.engine.seeksInProgress == 1)
        harness.reportTick(at: 10.5)
        #expect(harness.controller.playbackTimeSubject.value.currentTime == 100)
        harness.controller.setRepeatMode(.queue)
        #expect(harness.controller.snapshot.currentTime == 100)

        harness.engine.finishSeek()
        try await waitUntil(harness.controller.pendingSeekSnapshotTime == nil)
        harness.tick(to: 100.5)
        #expect(harness.controller.playbackTimeSubject.value.currentTime == 100.5)
    }

    @Test
    func `an earlier seek that lands does not end a newer one`() async throws {
        let harness = try await PlaybackHarness.playing()
        harness.engine.holdsSeeks = true
        harness.controller.seek(to: 60)
        try await waitUntil(harness.engine.seeksInProgress == 1)
        harness.controller.seek(to: 120)
        try await waitUntil(harness.engine.seeksInProgress == 2)
        harness.engine.finishSeek()
        try await waitUntil(harness.engine.seconds == 60)

        harness.reportTick(at: 60)
        #expect(harness.controller.playbackTimeSubject.value.currentTime == 120)
        harness.engine.finishSeek()
        try await waitUntil(harness.controller.pendingSeekSnapshotTime == nil)
        #expect(harness.controller.playbackTimeSubject.value.currentTime == 120)
    }

    @Test
    func `pausing after a seek and more playback keeps the real position`() async throws {
        let harness = try await PlaybackHarness.playing()
        harness.controller.seek(to: 30)
        try await waitUntil(harness.controller.pendingSeekSnapshotTime == nil)
        harness.tick(to: 60)

        harness.controller.pause()

        #expect(harness.controller.snapshot.currentTime == 60)
        #expect(harness.controller.playbackTimeSubject.value.currentTime == 60)
    }

    @Test
    func `previous past three seconds restarts the track and lands at zero`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 2)
        harness.tick(to: 20)

        harness.controller.previous()
        #expect(harness.controller.snapshot.currentTime == 0)
        harness.reportTick(at: 20.2)
        #expect(harness.controller.playbackTimeSubject.value.currentTime == 0)

        try await waitUntil(harness.controller.pendingSeekSnapshotTime == nil)
        #expect(harness.engine.seconds == 0)
        #expect(harness.controller.snapshot.currentTrack?.id == "track-0")
    }

    // MARK: - Views built while paused

    @Test
    func `the time row built while paused shows the position and the time left`() async throws {
        let harness = try await PlaybackHarness.playing()
        harness.tick(to: 65)
        harness.controller.pause()

        let row = NowPlayingPlaybackTimeRowView(playbackController: harness.controller)

        try await waitUntil(row.elapsedLabel.text == formattedPlaybackTime(65))
        #expect(row.remainingLabel.text == "-\(formattedPlaybackTime(PlaybackHarness.trackDuration - 65))")
    }

    @Test
    func `the time row follows a seek made while paused`() async throws {
        let harness = try await PlaybackHarness.playing()
        harness.tick(to: 65)
        harness.controller.pause()
        let row = NowPlayingPlaybackTimeRowView(playbackController: harness.controller)

        harness.controller.seek(to: 120)

        try await waitUntil(row.elapsedLabel.text == formattedPlaybackTime(120))
    }

    @Test
    func `the scrubber built while paused shows the position`() async throws {
        let harness = try await PlaybackHarness.playing()
        harness.tick(to: 45)
        harness.controller.pause()

        let scrubber = ProgressTrackView(playbackController: harness.controller)

        try await waitUntil(abs(scrubber.progress - 0.25) < 0.001)
    }

    @Test
    func `lyrics built while paused highlight the line at the position`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let track = try #require(makeSilentTracks(count: 1, in: sandbox).first)
        try environment.lyricsCacheStore.saveLyrics(
            "[00:00.00]First\n[00:40.00]Second\n[02:00.00]Third",
            for: track.id,
        )
        environment.playbackController.snapshot = makePausedSnapshot(of: track, at: 50)
        environment.playbackController.playbackTimeSubject.send((50, PlaybackHarness.trackDuration))

        let view = LyricTimelineView(environment: environment)
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)

        try await waitUntil(activeLines(in: view) == ["Second"])
    }

    @Test
    func `lyrics of a session restored after the view was built start at the saved line`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let track = try #require(makeSilentTracks(count: 1, in: sandbox).first)
        try environment.lyricsCacheStore.saveLyrics(
            "[00:00.00]First\n[00:40.00]Second\n[02:00.00]Third",
            for: track.id,
        )
        let view = LyricTimelineView(environment: environment)
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)

        environment.playbackController.snapshot = makePausedSnapshot(of: track, at: 130)
        environment.playbackController.playbackTimeSubject.send((130, PlaybackHarness.trackDuration))

        try await waitUntil(activeLines(in: view) == ["Third"])
    }

    // MARK: - Helpers

    private func activeLines(in view: LyricTimelineView) -> [String] {
        view.items.compactMap { item in
            guard case let .line(_, text, isActive) = item, isActive else { return nil }
            return text
        }
    }

    private func makePausedSnapshot(of track: PlaybackTrack, at time: TimeInterval) -> PlaybackSnapshot {
        PlaybackSnapshot(
            state: .paused,
            queue: [track],
            playerIndex: 0,
            currentTime: time,
            duration: PlaybackHarness.trackDuration,
            repeatMode: .off,
            shuffled: false,
            source: .library,
            isCurrentTrackLiked: false,
            outputDevice: nil,
        )
    }
}
