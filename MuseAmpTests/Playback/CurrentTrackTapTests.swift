import Foundation
import LNPopupController
@testable import MuseAmp
import MuseAmpDatabaseKit
import MuseAmpPlayerKit
import Testing
import UIKit

/// The primary action every song list forwards a row tap to. On the
/// current song: played 3 s or more it starts again from the top; under
/// 3 s Now Playing opens through the hook the app registers.
@Suite(.serialized)
@MainActor
struct CurrentTrackTapTests {
    // MARK: - Decision

    @Test
    func `the current song restarts from 3 s on and opens Now Playing before`() {
        let cases: [(elapsed: TimeInterval, action: CurrentTrackTapAction)] = [
            (0, .openNowPlaying),
            (1.5, .openNowPlaying),
            (2.99, .openNowPlaying),
            (3, .restart),
            (3.01, .restart),
            (45, .restart),
        ]
        for state in [PlaybackState.playing, .paused, .buffering] {
            for (elapsed, action) in cases {
                let decided = CurrentTrackTapAction.action(
                    tappedTrackID: "song",
                    currentTrackID: "song",
                    state: state,
                    elapsed: elapsed,
                )
                #expect(decided == action, "state=\(state) elapsed=\(elapsed)")
            }
        }
    }

    @Test
    func `another song, no current song or a stopped player is left to the list`() {
        #expect(CurrentTrackTapAction.action(
            tappedTrackID: "other",
            currentTrackID: "song",
            state: .playing,
            elapsed: 45,
        ) == nil)
        #expect(CurrentTrackTapAction.action(
            tappedTrackID: "song",
            currentTrackID: nil,
            state: .paused,
            elapsed: 0,
        ) == nil)
        for state in [PlaybackState.idle, .error("failed")] {
            #expect(CurrentTrackTapAction.action(
                tappedTrackID: "song",
                currentTrackID: "song",
                state: state,
                elapsed: 45,
            ) == nil)
        }
    }

    // MARK: - Current Song

    @Test
    func `playing for 3 s or more, a tap restarts the song and keeps the queue`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 3)
        let controller = harness.controller
        let tracks = controller.latestSnapshot.queue
        var opened = 0
        controller.presentNowPlaying = { opened += 1 }
        harness.tick(to: 45)

        var listRead = false
        let result = await controller.performPrimaryAction(
            on: tracks[0],
            at: 0,
            in: {
                listRead = true
                return tracks
            },
            source: .album(id: "other-album"),
        )

        #expect(result == .restarted)
        #expect(!listRead)
        #expect(opened == 0)
        #expect(harness.engine.seconds == 0)
        #expect(controller.latestSnapshot.currentTime == 0)
        #expect(controller.latestSnapshot.state == .playing)
        #expect(controller.latestSnapshot.currentTrack?.id == "track-0")
        #expect(controller.latestSnapshot.queue.map(\.id) == tracks.map(\.id))
        #expect(controller.latestSnapshot.source == .library)
    }

    @Test
    func `playing under 3 s, a tap opens Now Playing and leaves the song where it is`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 3)
        let controller = harness.controller
        let tracks = controller.latestSnapshot.queue
        var opened = 0
        controller.presentNowPlaying = { opened += 1 }
        harness.tick(to: 1.5)

        let result = await controller.performPrimaryAction(
            on: tracks[0],
            in: { tracks },
            source: .library,
        )

        #expect(result == .openedNowPlaying)
        #expect(opened == 1)
        #expect(harness.engine.seconds == 1.5)
        #expect(controller.latestSnapshot.state == .playing)
        #expect(controller.latestSnapshot.currentTrack?.id == "track-0")
        #expect(controller.latestSnapshot.queue.map(\.id) == tracks.map(\.id))
    }

    @Test
    func `paused at 3 s or more, a tap restarts the song and plays it`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 2)
        let controller = harness.controller
        let tracks = controller.latestSnapshot.queue
        var opened = 0
        controller.presentNowPlaying = { opened += 1 }
        harness.tick(to: 20)
        controller.pause()
        try #require(controller.latestSnapshot.state == .paused)

        let result = await controller.performPrimaryAction(
            on: tracks[0],
            in: { tracks },
            source: .library,
        )

        #expect(result == .restarted)
        #expect(opened == 0)
        #expect(harness.engine.seconds == 0)
        #expect(controller.latestSnapshot.currentTime == 0)
        #expect(controller.latestSnapshot.state == .playing)
        #expect(controller.latestSnapshot.queue.map(\.id) == ["track-0", "track-1"])
    }

    @Test
    func `paused under 3 s, a tap plays on and opens Now Playing`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 2)
        let controller = harness.controller
        let tracks = controller.latestSnapshot.queue
        var opened = 0
        controller.presentNowPlaying = { opened += 1 }
        harness.tick(to: 1)
        controller.pause()
        try #require(controller.latestSnapshot.state == .paused)

        let result = await controller.performPrimaryAction(
            on: tracks[0],
            in: { tracks },
            source: .library,
        )

        #expect(result == .openedNowPlaying)
        #expect(opened == 1)
        try await waitUntil(controller.latestSnapshot.state == .playing)
        #expect(harness.engine.seconds == 1)
        #expect(controller.latestSnapshot.queue.map(\.id) == ["track-0", "track-1"])
    }

    @Test
    func `a tap right after a restart opens Now Playing while the seek is still landing`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 2)
        let controller = harness.controller
        let tracks = controller.latestSnapshot.queue
        var opened = 0
        controller.presentNowPlaying = { opened += 1 }
        harness.tick(to: 45)
        harness.engine.holdsSeeks = true

        let firstTap = Task {
            await controller.performPrimaryAction(on: tracks[0], in: { tracks }, source: .library)
        }
        try await waitUntil(harness.engine.seeksInProgress == 1)
        // The player still reports 45 s; the seek's target counts.
        #expect(harness.engine.seconds == 45)

        let secondTap = await controller.performPrimaryAction(on: tracks[0], in: { tracks }, source: .library)
        #expect(secondTap == .openedNowPlaying)
        #expect(opened == 1)
        #expect(harness.engine.seeksInProgress == 1)

        harness.engine.finishSeek()
        #expect(await firstTap.value == .restarted)
        #expect(controller.latestSnapshot.currentTime == 0)
        #expect(opened == 1)
    }

    @Test
    func `without a registered hook a tap under 3 s still leaves the song alone`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 2)
        let controller = harness.controller
        let tracks = controller.latestSnapshot.queue
        harness.tick(to: 1)

        let result = await controller.performPrimaryAction(on: tracks[0], in: { tracks }, source: .library)

        #expect(result == .openedNowPlaying)
        #expect(harness.engine.seconds == 1)
        #expect(controller.latestSnapshot.currentTrack?.id == "track-0")
    }

    // MARK: - Other Songs

    @Test
    func `a tap on another song keeps the old way and opens nothing`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 3)
        let controller = harness.controller
        let tracks = controller.latestSnapshot.queue
        var opened = 0
        controller.presentNowPlaying = { opened += 1 }
        harness.tick(to: 1)

        // Already next: it plays.
        let skipped = await controller.performPrimaryAction(on: tracks[1], in: { tracks }, source: .library)

        #expect(skipped == .skippedToNext)
        #expect(controller.latestSnapshot.currentTrack?.id == "track-1")
        #expect(opened == 0)
    }

    @Test
    func `a playlist plays from the tapped row and shows its own failure`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 3)
        let controller = harness.controller
        let tracks = controller.latestSnapshot.queue
        var opened = 0
        controller.presentNowPlaying = { opened += 1 }
        let playlistID = UUID()

        let played = await controller.performPrimaryAction(
            on: tracks[2],
            at: 2,
            in: { tracks },
            source: .playlist(playlistID),
            start: .playList,
        )

        #expect(played == .played)
        #expect(controller.latestSnapshot.currentTrack?.id == "track-2")
        #expect(controller.latestSnapshot.source == .playlist(playlistID))
        #expect(opened == 0)

        let missing = PlaybackTrack(
            id: "missing",
            title: "Missing",
            artistName: "Artist",
            albumName: "Album",
            durationInSeconds: PlaybackHarness.trackDuration,
            localFileURL: harness.sandbox.baseDirectory.appending(path: "missing.wav"),
        )
        let failed = await controller.performPrimaryAction(
            on: missing,
            at: 0,
            in: { [missing] },
            source: .playlist(playlistID),
            start: .playList,
        )

        #expect(failed == .unplayable)
        #expect(controller.latestSnapshot.currentTrack?.id == "track-2")
    }

    @Test
    func `a lyrics row plays another song from its line and the current one by the 3 s rule`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 2)
        let controller = harness.controller
        let tracks = controller.latestSnapshot.queue
        var opened = 0
        controller.presentNowPlaying = { opened += 1 }
        harness.tick(to: 30)

        let restarted = await controller.performPrimaryAction(
            on: tracks[0],
            in: { tracks },
            source: .search(query: "line"),
            start: .lyricLine(60),
        )
        #expect(restarted == .restarted)
        #expect(harness.engine.seconds == 0)

        let lyricSong = try makeSilentTracks(count: 1, in: harness.sandbox, prefix: "lyric")[0]
        let played = await controller.performPrimaryAction(
            on: lyricSong,
            in: { [lyricSong] },
            source: .search(query: "line"),
            start: .lyricLine(42),
        )
        #expect(played == .played)
        #expect(controller.latestSnapshot.currentTrack?.id == "lyric-0")
        #expect(harness.engine.seconds == 42)
        let queued = controller.player.queue.orderedItems.map { PlaybackController.sourceTrackID(for: $0.id) }
        #expect(queued == ["track-0", "lyric-0", "track-1"])
        #expect(opened == 0)
    }

    // MARK: - Wiring

    @Test
    func `the app root registers the hook that opens the mini player of its layout`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controller = environment.playbackController
        controller.setUIPublishingSuspended(false)
        let tracks = try makeSilentTracks(count: 2, in: sandbox, isPlayable: true)
        let mainController = MainController(environment: environment)

        try await withWindow(showing: mainController, size: CGSize(width: 1024, height: 768)) { _ in
            #expect(controller.presentNowPlaying != nil)
            // The layout the window gives it: the sidebar one on Mac
            // Catalyst, where the tests run.
            let container: UIViewController = if mainController.currentLayoutMode == .compact {
                try #require(mainController.compactTabBarControllerIfLoaded)
            } else {
                mainController.popupContainerController
            }

            try #require(await controller.play(tracks: tracks, source: .library))
            defer { controller.stop() }
            controller.pause()
            try await waitUntil(container.popupPresentationState == .barPresented)

            let result = await controller.performPrimaryAction(on: tracks[0], in: { tracks }, source: .library)

            #expect(result == .openedNowPlaying)
            try await waitUntil(container.popupPresentationState == .open)
            #expect(controller.latestSnapshot.currentTrack?.id == "track-0")
            #expect(controller.latestSnapshot.queue.map(\.id) == ["track-0", "track-1"])
            container.closePopup(animated: false)
        }
    }

    @Test
    func `Songs forwards a row tap to the primary action`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controller = environment.playbackController
        controller.setUIPublishingSuspended(false)
        var opened = 0
        controller.presentNowPlaying = { opened += 1 }
        let tracks = try makeSilentTracks(count: 2, in: sandbox, isPlayable: true)
        try #require(await controller.play(tracks: tracks, source: .library))
        defer { controller.stop() }
        controller.pause()
        let row = LibrarySongRow(
            trackID: "track-0",
            albumID: "Album",
            title: "Track 0",
            artistName: "Artist",
            albumTitle: "Album",
            durationSeconds: 30,
            relativePath: "Artist/Album/track-0.wav",
        )
        let songs = SongsViewController(environment: environment)

        // Under 3 s: Now Playing opens and the paused song plays.
        await songs.playSong(row)
        #expect(opened == 1)
        #expect(controller.latestSnapshot.state != .paused)
        #expect(controller.latestSnapshot.queue.map(\.id) == ["track-0", "track-1"])

        controller.pause()
        controller.seek(to: 10)
        try await waitUntil(
            controller.pendingSeekSnapshotTime == nil && controller.currentTrackElapsedTime >= 9.9,
        )

        // 3 s or more: the song starts again and Now Playing is not asked.
        await songs.playSong(row)
        #expect(opened == 1)
        #expect(controller.latestSnapshot.currentTime == 0)
        #expect(controller.currentTrackElapsedTime < 3)
        #expect(controller.latestSnapshot.currentTrack?.id == "track-0")
        #expect(controller.latestSnapshot.queue.map(\.id) == ["track-0", "track-1"])
    }
}
