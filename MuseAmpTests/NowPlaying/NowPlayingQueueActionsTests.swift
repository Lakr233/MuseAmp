@testable import MuseAmp
import MuseAmpPlayerKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct NowPlayingQueueActionsTests {
    @Test(arguments: [
        (trackCount: 3, playerIndex: 0, isEnabled: true),
        (trackCount: 3, playerIndex: 1, isEnabled: false),
        (trackCount: 3, playerIndex: 2, isEnabled: false),
        (trackCount: 30, playerIndex: 0, isEnabled: true),
        (trackCount: 3, playerIndex: nil, isEnabled: false),
    ] as [(trackCount: Int, playerIndex: Int?, isEnabled: Bool)])
    func `Shuffle is enabled while at least two songs are still to come`(
        trackCount: Int,
        playerIndex: Int?,
        isEnabled: Bool,
    ) {
        let queue = (0 ..< trackCount).map {
            PlaybackTrack(id: "track-\($0)", title: "Track \($0)", artistName: "Artist")
        }
        let snapshot = NowPlayingQueueSnapshot.make(
            queue: queue,
            playerIndex: playerIndex,
            repeatMode: .off,
            isShuffleFeedbackActive: false,
            title: "Queue",
        )
        #expect(snapshot.headerContent.isShuffleEnabled == isEnabled)
    }

    /// Adding or removing songs does not change what Now Playing presents of
    /// the current track, so its presentation state is not refreshed then.
    @Test
    func `Shuffle works on songs added after the current track started`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controller = environment.playbackController
        controller.setUIPublishingSuspended(false)
        let tracks = try makeSilentTracks(count: 12, in: sandbox, isPlayable: true)
        let started = await controller.play(tracks: [tracks[0]], source: .library)
        try #require(started)
        defer { controller.stop() }
        let nowPlaying = NowPlayingCompactController(environment: environment)
        nowPlaying.loadViewIfNeeded()
        _ = await controller.addToQueue(Array(tracks.dropFirst()))
        let added = controller.latestSnapshot.upcoming.map(\.id)
        try #require(added.count == 11)

        nowPlaying.queueSectionView.onToggleShuffle()

        try await waitUntil(controller.latestSnapshot.upcoming.map(\.id) != added)
        #expect(Set(controller.latestSnapshot.upcoming.map(\.id)) == Set(added))
    }

    @Test
    func `Play Next takes the song at that row after the queue changed`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controller = environment.playbackController
        controller.setUIPublishingSuspended(false)
        let tracks = try makeSilentTracks(count: 5, in: sandbox, isPlayable: true)
        let started = await controller.play(tracks: tracks, source: .library)
        try #require(started)
        defer { controller.stop() }
        controller.setShuffle(false)
        let nowPlaying = NowPlayingCompactController(environment: environment)
        nowPlaying.loadViewIfNeeded()
        controller.removeFromQueue(at: 1)
        try #require(controller.latestSnapshot.queue.map(\.id) == ["track-0", "track-2", "track-3", "track-4"])

        // What a played row's Play Next runs: the row's song as the queue
        // holds it now.
        await nowPlaying.queueMenus.playQueueItemNext(at: 2)

        try await waitUntil(controller.latestSnapshot.upcoming.first?.id == "track-3")
    }

    @Test
    func `a queue row's menu does nothing once the queue moved under it`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controller = environment.playbackController
        controller.setUIPublishingSuspended(false)
        let tracks = try makeSilentTracks(count: 5, in: sandbox, isPlayable: true)
        let started = await controller.play(tracks: tracks, source: .library)
        try #require(started)
        defer { controller.stop() }
        controller.setShuffle(false)
        let nowPlaying = NowPlayingCompactController(environment: environment)
        nowPlaying.loadViewIfNeeded()
        let menus = nowPlaying.queueMenus
        func removal(at index: Int) throws -> (MenuPlanItem, MenuRequest, MenuFacts) {
            let request = menus.makeRequest(.queueItem(index: index, song: SongRef(controller.latestSnapshot.queue[index])))
            let facts = menus.factsSource.quickFacts(for: request)
            let item = try #require(MenuFixtures.item(.removeFromQueue, in: MenuPlanner.plan(request, facts: facts)))
            return (item, request, facts)
        }

        // The menu opened on track-2; then track-1 left, so row 2 is
        // track-3 now.
        let stale = try removal(at: 2)
        controller.removeFromQueue(at: 1)
        try #require(controller.latestSnapshot.queue.map(\.id) == ["track-0", "track-2", "track-3", "track-4"])
        menus.perform(stale.0, request: stale.1, facts: stale.2)
        let current = try removal(at: 3)
        menus.perform(current.0, request: current.1, facts: current.2)

        try await waitUntil(controller.latestSnapshot.queue.count == 3)
        #expect(controller.latestSnapshot.queue.map(\.id) == ["track-0", "track-2", "track-3"])
    }
}
