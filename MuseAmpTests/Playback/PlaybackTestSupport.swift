import AVFoundation
import CoreMedia
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
@testable import MuseAmpPlayerKit
import Testing

/// Plays nothing and never moves its clock, so only the times a test sets
/// reach the playback controller. With `holdsSeeks` a seek stays in progress
/// until `finishSeek()`, as a real one does for a moment.
@MainActor
final class StubPlaybackEngine: AudioPlaybackEngine {
    var holdsSeeks = false
    private(set) var rate: Float = 0
    private(set) var currentAVItem: AVPlayerItem?
    /// Every file the player was handed, in order.
    private(set) var loadedURLs: [URL] = []
    private var time: CMTime = .zero
    private var heldSeeks: [CheckedContinuation<Void, Never>] = []

    var mediaCenterPlayer: AVPlayer? {
        nil
    }

    var seconds: TimeInterval {
        get { time.seconds }
        set { time = CMTime(seconds: newValue, preferredTimescale: 600) }
    }

    var seeksInProgress: Int {
        heldSeeks.count
    }

    /// Lands the oldest seek in progress.
    func finishSeek() {
        guard !heldSeeks.isEmpty else { return }
        heldSeeks.removeFirst().resume()
    }

    func replaceCurrentItem(with item: AVPlayerItem?) {
        currentAVItem = item
        if let url = (item?.asset as? AVURLAsset)?.url {
            loadedURLs.append(url)
        }
        time = .zero
    }

    func play() {
        rate = 1
    }

    func pause() {
        rate = 0
    }

    func seek(to time: CMTime) async -> Bool {
        if holdsSeeks {
            await withCheckedContinuation { heldSeeks.append($0) }
        }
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
        "stub-time-observer" as NSString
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

/// A playback controller on a stub engine, with a queue of silent tracks
/// that each claim to last three minutes.
@MainActor
struct PlaybackHarness {
    static let trackDuration: TimeInterval = 180

    let sandbox: TestLibrarySandbox
    let engine: StubPlaybackEngine
    let controller: PlaybackController

    /// Passing an earlier harness relaunches the app on the same library.
    init(relaunching previous: PlaybackHarness? = nil) throws {
        sandbox = previous?.sandbox ?? TestLibrarySandbox()
        engine = StubPlaybackEngine()
        let paths = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try paths.ensureDirectoriesExist()
        let database = try previous?.controller.database ?? sandbox.makeDatabase()
        controller = PlaybackController(
            database: database,
            metadataReader: EmbeddedMetadataReader(),
            paths: paths,
            playlistStore: PlaylistStore(database: database),
            player: MusicPlayer(engine: engine),
        )
    }

    static func playing(trackCount: Int = 1) async throws -> PlaybackHarness {
        let harness = try PlaybackHarness()
        harness.controller.setUIPublishingSuspended(false)
        let tracks = try makeSilentTracks(count: trackCount, in: harness.sandbox)
        let started = await harness.controller.play(tracks: tracks, source: .library)
        try #require(started)
        return harness
    }

    /// Moves the engine's clock and reports the tick, as the real player does.
    func tick(to seconds: TimeInterval) {
        engine.seconds = seconds
        reportTick(at: seconds)
    }

    /// Reports a tick without moving the clock: a late one from before a seek.
    func reportTick(at seconds: TimeInterval) {
        controller.musicPlayer(MusicPlayer(engine: engine), didUpdateTime: seconds, duration: Self.trackDuration)
    }
}

/// Tracks for the stub engine, which never opens their files. With
/// `isPlayable` the files hold silent audio for the real engine, which skips
/// a track it cannot open.
@MainActor
func makeSilentTracks(
    count: Int,
    in sandbox: TestLibrarySandbox,
    prefix: String = "track",
    isPlayable: Bool = false,
) throws -> [PlaybackTrack] {
    let audio = isPlayable ? makeSilentWAV(seconds: 30) : Data([0])
    let paths = LibraryPaths(baseDirectory: sandbox.baseDirectory)
    return try (0 ..< count).map { index in
        let url = paths.absoluteAudioURL(for: "Artist/Album/\(prefix)-\(index).wav")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try audio.write(to: url)
        return PlaybackTrack(
            id: "\(prefix)-\(index)",
            title: "Track \(index)",
            artistName: "Artist",
            albumName: "Album",
            durationInSeconds: PlaybackHarness.trackDuration,
            localFileURL: url,
        )
    }
}

/// 8 kHz, 8-bit mono, where 128 is silence.
private func makeSilentWAV(seconds: UInt32) -> Data {
    let sampleRate: UInt32 = 8000
    let dataSize = sampleRate * seconds
    var data = Data()
    func append(_ value: some FixedWidthInteger) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    data.append(Data("RIFF".utf8))
    append(36 + dataSize)
    data.append(Data("WAVEfmt ".utf8))
    append(UInt32(16))
    append(UInt16(1)) // PCM
    append(UInt16(1)) // channels
    append(sampleRate)
    append(sampleRate) // bytes per second
    append(UInt16(1)) // bytes per frame
    append(UInt16(8)) // bits per sample
    data.append(Data("data".utf8))
    append(dataSize)
    data.append(Data(repeating: 128, count: Int(dataSize)))
    return data
}

/// Interfaces apply state on a later main-queue turn, and suites run in
/// parallel, so the wait has a deadline instead of a fixed sleep.
@MainActor
func waitUntil(
    timeout: TimeInterval = 30,
    _ condition: @autoclosure () -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation,
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(condition(), sourceLocation: sourceLocation)
}
