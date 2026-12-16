import AVFoundation
import CoreMedia
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
@testable import MuseAmpPlayerKit
import Testing

@Suite(.serialized)
@MainActor
final class PlaybackControllerLyricStartTests {
    /// Kept for the whole test: its directory holds the audio files.
    let sandbox = TestLibrarySandbox()
    let engine = LyricStartTestEngine()
    let locations: LibraryPaths
    let controller: PlaybackController

    init() throws {
        locations = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try locations.ensureDirectoriesExist()
        let database = try sandbox.makeDatabase()
        controller = PlaybackController(
            database: database,
            metadataReader: EmbeddedMetadataReader(),
            paths: locations,
            playlistStore: PlaylistStore(database: database),
            player: MusicPlayer(engine: engine),
        )
        controller.setUIPublishingSuspended(false)
    }

    private func makeTrack(_ id: String) throws -> PlaybackTrack {
        let url = locations.absoluteAudioURL(for: "Artist/Album/\(id).wav")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try silentWAV().write(to: url)
        return PlaybackTrack(id: id, title: id, artistName: "Artist", localFileURL: url)
    }

    private func missingTrack(_ id: String) -> PlaybackTrack {
        PlaybackTrack(
            id: id,
            title: id,
            artistName: "Artist",
            localFileURL: locations.absoluteAudioURL(for: "Artist/Album/\(id)-missing.wav"),
        )
    }

    private var queueTrackIDs: [String] {
        controller.player.queue.orderedItems.map { PlaybackController.sourceTrackID(for: $0.id) }
    }

    private func expectSeekBeforePlay(since start: Int, seconds: TimeInterval) {
        let calls = engine.calls[start...]
        guard let seek = calls.lastIndex(of: "seek \(Int(seconds))") else {
            Issue.record("expected a seek to \(seconds), got \(Array(calls))")
            return
        }
        if let replace = calls.lastIndex(of: "replace") {
            #expect(replace < seek)
            #expect(!calls[replace ..< seek].contains("play"), "the opening must not play before the seek")
        }
        #expect(calls.last == "play")
    }

    @Test
    func `idle plays the listed lyric songs from the chosen line`() async throws {
        let tracks = try ["a", "b", "c"].map(makeTrack)

        let started = await controller.play(tracks[1], at: 12, queueIfIdle: tracks, source: .library)

        #expect(started)
        #expect(controller.latestSnapshot.currentTrack?.id == "b")
        #expect(controller.latestSnapshot.currentTime == 12)
        #expect(queueTrackIDs == ["b", "c"])
        expectSeekBeforePlay(since: 0, seconds: 12)
    }

    @Test
    func `playing inserts the song after the current one and keeps the queue`() async throws {
        let tracks = try ["a", "b", "c"].map(makeTrack)
        #expect(await controller.play(tracks: tracks, source: .library))
        let lyricSong = try makeTrack("lyric")
        let start = engine.calls.count

        let started = await controller.play(lyricSong, at: 20, queueIfIdle: [lyricSong], source: .library)

        #expect(started)
        #expect(controller.latestSnapshot.currentTrack?.id == "lyric")
        #expect(queueTrackIDs == ["a", "lyric", "b", "c"])
        #expect(engine.calls[start...].first == "pause")
        expectSeekBeforePlay(since: start, seconds: 20)
    }

    @Test
    func `the current song seeks and plays`() async throws {
        let tracks = try ["a", "b"].map(makeTrack)
        #expect(await controller.play(tracks: tracks, source: .library))
        controller.pause()
        let start = engine.calls.count

        let started = await controller.play(tracks[0], at: 7, queueIfIdle: tracks, source: .library)

        #expect(started)
        #expect(queueTrackIDs == ["a", "b"])
        #expect(controller.player.state == .playing)
        #expect(Array(engine.calls[start...]) == ["seek 7", "play"])
    }

    @Test
    func `a shuffled queue keeps its original order`() async throws {
        let tracks = try (0 ..< 6).map { try makeTrack("s\($0)") }
        #expect(await controller.play(tracks: tracks, startAt: 0, source: .library, shuffle: true))
        let lyricSong = try makeTrack("lyric")

        #expect(await controller.play(lyricSong, at: 5, queueIfIdle: [], source: .library))
        #expect(controller.player.queue.totalCount == 7)
        controller.setShuffle(false)

        // The order before shuffle is kept; the new song is added after it.
        let canonical = controller.player.playbackQueue.items.map { PlaybackController.sourceTrackID(for: $0.id) }
        #expect(canonical == tracks.map(\.id) + ["lyric"])
        #expect(controller.latestSnapshot.currentTrack?.id == "lyric")
    }

    @Test
    func `an unplayable song plays nothing else`() async throws {
        let missing = missingTrack("gone")
        let other = try makeTrack("other")
        #expect(await controller.play(missing, at: 3, queueIfIdle: [other, missing], source: .library) == false)
        #expect(controller.player.queue.totalCount == 0)

        #expect(await controller.play(tracks: [other], source: .library))
        #expect(await controller.play(missing, at: 3, queueIfIdle: [missing], source: .library) == false)
        #expect(controller.latestSnapshot.currentTrack?.id == "other")
        #expect(queueTrackIDs == ["other"])
    }

    private func silentWAV(sampleRate: UInt32 = 8000, seconds: Double = 30) -> Data {
        let frames = UInt32(Double(sampleRate) * seconds)
        let dataSize = frames * 2
        var data = Data()
        func append(_ text: String) {
            data.append(contentsOf: Array(text.utf8))
        }
        func append(_ value: some FixedWidthInteger) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append("RIFF")
        append(UInt32(36 + dataSize))
        append("WAVE")
        append("fmt ")
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(sampleRate)
        append(sampleRate * 2)
        append(UInt16(2))
        append(UInt16(16))
        append("data")
        append(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }
}

@MainActor
final class LyricStartTestEngine: AudioPlaybackEngine {
    /// replace, play, pause and "seek <seconds>" in the order called.
    private(set) var calls: [String] = []
    private var currentRate: Float = 0
    private var time: CMTime = .zero
    private var item: AVPlayerItem?

    var rate: Float {
        currentRate
    }

    var currentAVItem: AVPlayerItem? {
        item
    }

    var mediaCenterPlayer: AVPlayer? {
        nil
    }

    func replaceCurrentItem(with item: AVPlayerItem?) {
        calls.append("replace")
        self.item = item
    }

    func play() {
        calls.append("play")
        currentRate = 1
    }

    func pause() {
        calls.append("pause")
        currentRate = 0
    }

    func seek(to time: CMTime) async -> Bool {
        calls.append("seek \(Int(time.seconds))")
        self.time = time
        return true
    }

    func currentTime() -> CMTime {
        time
    }

    func addPeriodicTimeObserver(
        forInterval _: CMTime,
        queue _: DispatchQueue?,
        using _: @escaping @Sendable (CMTime) -> Void,
    ) -> Any {
        "lyric-start-test-observer" as NSString
    }

    func removeTimeObserver(_: Any) {}

    func preloadNextItem(_: AVPlayerItem?) {}

    func hasAdvancedToPreloadedItem() -> Bool {
        false
    }

    func advanceToPreloadedItem() -> Bool {
        false
    }

    func clearPreloadedReference() {}
}
