import Foundation
@testable import MuseAmp
import MuseAmpPlayerKit
import Testing

/// The player's own order (seek before play, no opening) is covered by
/// MusicPlayerImmediateStartTests; these cover the controller's three cases.
@Suite(.serialized)
@MainActor
struct PlaybackControllerLyricStartTests {
    let harness: PlaybackHarness

    init() throws {
        harness = try PlaybackHarness()
        harness.controller.setUIPublishingSuspended(false)
    }

    private var controller: PlaybackController {
        harness.controller
    }

    private var queueTrackIDs: [String] {
        controller.player.queue.orderedItems.map { PlaybackController.sourceTrackID(for: $0.id) }
    }

    private func makeTracks(_ count: Int, prefix: String = "track") throws -> [PlaybackTrack] {
        try makeSilentTracks(count: count, in: harness.sandbox, prefix: prefix)
    }

    @Test
    func `idle plays the listed lyric songs from the chosen line`() async throws {
        let tracks = try makeTracks(3)

        #expect(await controller.play(tracks[1], at: 12, queueIfIdle: tracks, source: .library))

        #expect(controller.latestSnapshot.currentTrack?.id == "track-1")
        #expect(controller.latestSnapshot.currentTime == 12)
        #expect(harness.engine.seconds == 12)
        #expect(queueTrackIDs == ["track-1", "track-2"])
    }

    @Test
    func `playing inserts the song after the current one and keeps the queue`() async throws {
        let tracks = try makeTracks(3)
        #expect(await controller.play(tracks: tracks, source: .library))
        let lyricSong = try makeTracks(1, prefix: "lyric")[0]

        #expect(await controller.play(lyricSong, at: 20, queueIfIdle: [lyricSong], source: .library))

        #expect(controller.latestSnapshot.currentTrack?.id == "lyric-0")
        #expect(harness.engine.seconds == 20)
        #expect(queueTrackIDs == ["track-0", "lyric-0", "track-1", "track-2"])
    }

    @Test
    func `the current song seeks and plays`() async throws {
        let tracks = try makeTracks(2)
        #expect(await controller.play(tracks: tracks, source: .library))
        controller.pause()
        let loads = harness.engine.loadedURLs.count
        harness.engine.holdsSeeks = true

        let started = Task { await controller.play(tracks[0], at: 7, queueIfIdle: tracks, source: .library) }
        try await waitUntil(harness.engine.seeksInProgress == 1)
        #expect(harness.engine.rate == 0, "nothing plays before the seek lands")
        harness.engine.finishSeek()

        #expect(await started.value)
        #expect(queueTrackIDs == ["track-0", "track-1"])
        #expect(controller.player.state == .playing)
        #expect(harness.engine.seconds == 7)
        #expect(harness.engine.loadedURLs.count == loads)
    }

    @Test
    func `an unplayable song plays nothing else`() async throws {
        let missing = PlaybackTrack(
            id: "gone",
            title: "Gone",
            artistName: "Artist",
            localFileURL: harness.sandbox.baseDirectory.appendingPathComponent("missing.wav"),
        )
        let other = try makeTracks(1)[0]
        #expect(await controller.play(missing, at: 3, queueIfIdle: [other, missing], source: .library) == false)
        #expect(controller.player.queue.totalCount == 0)

        #expect(await controller.play(tracks: [other], source: .library))
        #expect(await controller.play(missing, at: 3, queueIfIdle: [missing], source: .library) == false)
        #expect(controller.latestSnapshot.currentTrack?.id == "track-0")
        #expect(queueTrackIDs == ["track-0"])
    }
}
