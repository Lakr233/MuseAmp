//
//  MusicPlayerImmediateStartTests.swift
//  MuseAmpPlayerKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import CoreMedia
import Foundation
@testable import MuseAmpPlayerKit
import Testing

@Suite(.serialized)
@MainActor
struct MusicPlayerImmediateStartTests {
    private func makeItem(_ id: String) -> PlayerItem {
        PlayerItem(
            id: id,
            url: URL(fileURLWithPath: "/dev/null/\(id).mp3"),
            title: id,
            artist: "Artist",
            album: "Album",
            durationInSeconds: 200,
        )
    }

    /// The engine never plays between attaching the new item and seeking it.
    private func expectNoOpening(_ calls: ArraySlice<String>) {
        guard let replace = calls.lastIndex(of: "replace"), let seek = calls.lastIndex(of: "seek") else {
            Issue.record("expected a replace and a seek, got \(calls)")
            return
        }
        #expect(replace < seek)
        #expect(!calls[replace ..< seek].contains("play"))
        #expect(calls.last == "play")
        if let pause = calls.firstIndex(of: "pause") {
            #expect(pause < replace)
        }
    }

    @Test
    func `idle starts the item alone at the time`() async {
        let engine = MockAudioPlaybackEngine()
        let player = MusicPlayer(engine: engine)

        await player.startItemImmediately(makeItem("song"), at: 42)

        #expect(player.state == .playing)
        #expect(player.queue.orderedItems.map(\.id) == ["song"])
        #expect(engine.lastSeekTime == CMTime(seconds: 42, preferredTimescale: 600))
        expectNoOpening(engine.calls[...])
    }

    @Test
    func `playing inserts the item after the current one and moves to it`() async {
        let engine = MockAudioPlaybackEngine()
        let player = MusicPlayer(engine: engine)
        let delegate = MockDelegate()
        player.delegate = delegate
        player.startPlayback(items: MusicPlayerTests.makeItems(3))
        let before = engine.calls.count

        await player.startItemImmediately(makeItem("lyric"), at: 30)

        let queue = player.queue
        #expect(queue.history.map(\.id) == ["track-0"])
        #expect(queue.nowPlaying?.id == "lyric")
        #expect(queue.upcoming.map(\.id) == ["track-1", "track-2"])
        #expect(player.state == .playing)
        #expect(engine.calls[before...].first == "pause")
        expectNoOpening(engine.calls[before...])
        #expect(delegate.transitions.last?.0?.id == "lyric")
    }

    @Test
    func `a shuffled queue keeps its original order`() async {
        let engine = MockAudioPlaybackEngine()
        let player = MusicPlayer(engine: engine)
        let items = MusicPlayerTests.makeItems(6)
        player.startPlayback(items: items, startIndex: 0, shuffle: true)

        await player.startItemImmediately(makeItem("lyric"), at: 10)
        #expect(player.queue.nowPlaying?.id == "lyric")
        #expect(player.queue.totalCount == 7)

        player.shuffled = false
        // The order before shuffle is kept; the new item is added after it.
        #expect(player.playbackQueue.items.map(\.id) == items.map(\.id) + ["lyric"])
        #expect(player.queue.nowPlaying?.id == "lyric")
    }

    @Test
    func `a fresh queue starts at the chosen item and time without shuffle`() async {
        let engine = MockAudioPlaybackEngine()
        let player = MusicPlayer(engine: engine)
        let items = MusicPlayerTests.makeItems(4)

        await player.startPlayback(items: items, startIndex: 2, at: 15)

        #expect(player.queue.nowPlaying?.id == "track-2")
        #expect(player.queue.upcoming.map(\.id) == ["track-3"])
        #expect(!player.queue.shuffled)
        #expect(engine.lastSeekTime == CMTime(seconds: 15, preferredTimescale: 600))
        expectNoOpening(engine.calls[...])
    }

    @Test
    func `time zero plays from the start without a seek`() async {
        let engine = MockAudioPlaybackEngine()
        let player = MusicPlayer(engine: engine)

        await player.startItemImmediately(makeItem("song"), at: 0)

        #expect(engine.seekCallCount == 0)
        #expect(player.state == .playing)
    }

    @Test
    func `an index outside the items starts nothing`() async {
        let engine = MockAudioPlaybackEngine()
        let player = MusicPlayer(engine: engine)

        await player.startPlayback(items: MusicPlayerTests.makeItems(2), startIndex: 5, at: 3)

        #expect(player.queue.totalCount == 0)
        #expect(engine.playCallCount == 0)
    }
}
