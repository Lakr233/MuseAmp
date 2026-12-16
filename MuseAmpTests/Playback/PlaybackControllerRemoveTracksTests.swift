import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import MuseAmpPlayerKit
import Testing

@Suite(.serialized)
@MainActor
struct PlaybackControllerRemoveTracksTests {
    /// Lives as long as the test, so the audio files stay on disk while the
    /// player loads them: the sandbox deletes its folder when released.
    private let sandbox = TestLibrarySandbox()

    @Test
    func `removeTracksFromQueue removes upcoming track`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 3)
        #expect(controller.latestSnapshot.upcoming.count == 2)

        controller.removeTracksFromQueue(trackIDs: [tracks[1].id])

        #expect(controller.latestSnapshot.upcoming.map(\.id) == [tracks[2].id])
        #expect(controller.latestSnapshot.currentTrack?.id == tracks[0].id)
    }

    @Test
    func `removeTracksFromQueue removes multiple upcoming tracks`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 4)
        #expect(controller.latestSnapshot.upcoming.count == 3)

        controller.removeTracksFromQueue(trackIDs: [tracks[1].id, tracks[3].id])

        #expect(controller.latestSnapshot.upcoming.map(\.id) == [tracks[2].id])
        #expect(controller.latestSnapshot.currentTrack?.id == tracks[0].id)
    }

    @Test
    func `removeTracksFromQueue skips current track when upcoming exists`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 3)
        #expect(controller.latestSnapshot.currentTrack?.id == tracks[0].id)

        controller.removeTracksFromQueue(trackIDs: [tracks[0].id])

        #expect(controller.latestSnapshot.currentTrack?.id == tracks[1].id)
    }

    @Test
    func `removeTracksFromQueue stops playback when current track is only track`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 1)
        #expect(controller.latestSnapshot.currentTrack?.id == tracks[0].id)
        #expect(controller.latestSnapshot.state.isActive)

        controller.removeTracksFromQueue(trackIDs: [tracks[0].id])

        #expect(controller.latestSnapshot.state == .idle)
    }

    @Test
    func `removeTracksFromQueue removes current and upcoming tracks together`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 3)

        controller.removeTracksFromQueue(trackIDs: [tracks[0].id, tracks[1].id])

        #expect(controller.latestSnapshot.currentTrack?.id == tracks[2].id)
    }

    @Test
    func `removeTracksFromQueue with empty set is no-op`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 2)

        controller.removeTracksFromQueue(trackIDs: [])

        #expect(controller.latestSnapshot.currentTrack?.id == tracks[0].id)
        #expect(controller.latestSnapshot.upcoming.count == 1)
    }

    @Test
    func `removeTracksFromQueue with unknown IDs is no-op`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 2)

        controller.removeTracksFromQueue(trackIDs: ["nonexistent-id"])

        #expect(controller.latestSnapshot.currentTrack?.id == tracks[0].id)
        #expect(controller.latestSnapshot.upcoming.count == 1)
    }

    @Test
    func `removeTracksFromQueue removes played tracks from history`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 3)
        controller.next()
        #expect(controller.latestSnapshot.history.map(\.id) == [tracks[0].id])

        controller.removeTracksFromQueue(trackIDs: [tracks[0].id])

        #expect(controller.latestSnapshot.history.isEmpty)
        #expect(controller.latestSnapshot.currentTrack?.id == tracks[1].id)
        #expect(controller.latestSnapshot.upcoming.map(\.id) == [tracks[2].id])
    }

    @Test
    func `removeTracksFromQueue removes tracks passed over when playback started mid-list`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 3, startAt: 2)
        controller.setRepeatMode(.queue)

        controller.removeTracksFromQueue(trackIDs: [tracks[0].id])
        controller.next()

        #expect(controller.latestSnapshot.currentTrack?.id == tracks[1].id)
        #expect(!controller.latestSnapshot.queue.map(\.id).contains(tracks[0].id))
    }

    @Test
    func `removing the playing last track with repeat all continues from the first track`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 3, startAt: 2)
        controller.setRepeatMode(.queue)

        controller.removeTracksFromQueue(trackIDs: [tracks[2].id])

        #expect(controller.latestSnapshot.state.isActive)
        #expect(controller.latestSnapshot.currentTrack?.id == tracks[0].id)
        #expect(controller.latestSnapshot.queue.map(\.id) == [tracks[0].id, tracks[1].id])
    }

    @Test
    func `removing the playing last track with repeat one continues from the first track`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 3)
        controller.next()
        controller.next()
        controller.setRepeatMode(.track)

        controller.removeTracksFromQueue(trackIDs: [tracks[2].id])

        #expect(controller.latestSnapshot.state.isActive)
        #expect(controller.latestSnapshot.currentTrack?.id == tracks[0].id)
        #expect(controller.latestSnapshot.repeatMode == .track)
        #expect(!controller.latestSnapshot.queue.map(\.id).contains(tracks[2].id))
    }

    @Test
    func `removing the playing current row at the end with repeat all keeps playing`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 2)
        controller.next()
        controller.setRepeatMode(.queue)
        let playerIndex = try #require(controller.latestSnapshot.playerIndex)

        controller.removeFromQueue(at: playerIndex)

        #expect(controller.latestSnapshot.state.isActive)
        #expect(controller.latestSnapshot.queue.map(\.id) == [tracks[0].id])
    }

    @Test
    func `removing the only track with repeat all stops playback`() async throws {
        let (controller, tracks) = try await makeControllerPlaying(trackCount: 1)
        controller.setRepeatMode(.queue)

        controller.removeTracksFromQueue(trackIDs: [tracks[0].id])

        #expect(controller.latestSnapshot.state == .idle)
    }

    @Test
    func `a song removed from the library leaves the queue without the screen asking`() async throws {
        let harness = try PlaybackHarness()
        let controller = harness.controller
        controller.setUIPublishingSuspended(false)
        var records: [AudioTrackRecord] = []
        for index in 0 ..< 3 {
            let record = makeMockTrack(
                trackID: "library-\(index)",
                relativePath: "Artist/Album/library-\(index).m4a",
                title: "Library \(index)",
            )
            try await records.append(harness.sandbox.ingestTrack(record, into: controller.database))
        }
        let tracks = records.map { $0.playbackTrack(paths: controller.paths) }
        let started = await controller.play(tracks: tracks, source: .library)
        try #require(started)
        controller.next()
        #expect(controller.latestSnapshot.history.map(\.id) == [tracks[0].id])

        // As the skipped-songs list does: it removes the song from the
        // library and never calls the playback controller.
        controller.database.removeTrack(trackID: tracks[0].id)

        try await waitUntil(controller.latestSnapshot.history.isEmpty)
        #expect(controller.latestSnapshot.queue.map(\.id) == [tracks[1].id, tracks[2].id])
        #expect(controller.latestSnapshot.currentTrack?.id == tracks[1].id)
    }

    @Test
    func `removing the playing song and the next one from the library never starts the deleted one`() async throws {
        let harness = try PlaybackHarness()
        let controller = harness.controller
        controller.setUIPublishingSuspended(false)
        var records: [AudioTrackRecord] = []
        for index in 0 ..< 3 {
            let record = makeMockTrack(
                trackID: "batch-\(index)",
                relativePath: "Artist/Album/batch-\(index).m4a",
                title: "Batch \(index)",
            )
            try await records.append(harness.sandbox.ingestTrack(record, into: controller.database))
        }
        let tracks = records.map { $0.playbackTrack(paths: controller.paths) }
        let started = await controller.play(tracks: tracks, source: .library)
        try #require(started)
        let deletedNext = try #require(tracks[1].localFileURL?.lastPathComponent)
        let survivor = try #require(tracks[2].localFileURL?.lastPathComponent)

        // As the skipped-songs list does with two selected songs: one
        // removal each, and the library reports each one on its own.
        controller.database.removeTrack(trackID: tracks[0].id)
        controller.database.removeTrack(trackID: tracks[1].id)

        try await waitUntil(controller.latestSnapshot.currentTrack?.id == tracks[2].id)
        #expect(controller.latestSnapshot.queue.map(\.id) == [tracks[2].id])
        let loadedFiles = harness.engine.loadedURLs.map(\.lastPathComponent)
        #expect(loadedFiles.contains(survivor))
        #expect(!loadedFiles.contains(deletedNext))
    }

    // MARK: - Helpers

    private func makeControllerPlaying(
        trackCount: Int,
        startAt startIndex: Int? = nil,
    ) async throws -> (PlaybackController, [PlaybackTrack]) {
        let locations = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try locations.ensureDirectoriesExist()
        let database = try sandbox.makeDatabase()
        let playlistStore = PlaylistStore(database: database)

        let controller = PlaybackController(
            database: database,
            metadataReader: EmbeddedMetadataReader(),
            paths: locations,
            playlistStore: playlistStore,
        )
        controller.setUIPublishingSuspended(false)

        var tracks: [PlaybackTrack] = []
        for i in 0 ..< trackCount {
            let url = try makeLocalAudioFile(
                locations: locations,
                relativePath: "Artist/Album/Track\(i).wav",
            )
            tracks.append(PlaybackTrack(
                id: "track-\(i)",
                title: "Track \(i)",
                artistName: "Artist",
                localFileURL: url,
            ))
        }

        let started = await controller.play(tracks: tracks, startAt: startIndex, source: .library)
        #expect(started == true)

        return (controller, tracks)
    }

    private func makeLocalAudioFile(
        locations: LibraryPaths,
        relativePath: String,
    ) throws -> URL {
        let fileURL = locations.absoluteAudioURL(for: relativePath)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try makeSilentWAVData().write(to: fileURL)
        return fileURL
    }

    private func makeSilentWAVData(
        sampleRate: UInt32 = 8000,
        duration: TimeInterval = 30,
    ) -> Data {
        let channelCount: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = UInt32(bitsPerSample / 8)
        let frameCount = UInt32(max(Int((Double(sampleRate) * duration).rounded()), 1))
        let byteRate = sampleRate * UInt32(channelCount) * bytesPerSample
        let blockAlign = channelCount * UInt16(bytesPerSample)
        let dataSize = frameCount * UInt32(blockAlign)
        let riffChunkSize = 36 + dataSize

        var data = Data()
        data.append("RIFF".data(using: .ascii)!)
        data.append(littleEndianBytes(riffChunkSize))
        data.append("WAVE".data(using: .ascii)!)
        data.append("fmt ".data(using: .ascii)!)
        data.append(littleEndianBytes(UInt32(16)))
        data.append(littleEndianBytes(UInt16(1)))
        data.append(littleEndianBytes(channelCount))
        data.append(littleEndianBytes(sampleRate))
        data.append(littleEndianBytes(byteRate))
        data.append(littleEndianBytes(blockAlign))
        data.append(littleEndianBytes(bitsPerSample))
        data.append("data".data(using: .ascii)!)
        data.append(littleEndianBytes(dataSize))
        data.append(Data(count: Int(dataSize)))
        return data
    }

    private func littleEndianBytes<T: FixedWidthInteger>(_ value: T) -> Data {
        var littleEndianValue = value.littleEndian
        return Data(bytes: &littleEndianValue, count: MemoryLayout<T>.size)
    }
}
