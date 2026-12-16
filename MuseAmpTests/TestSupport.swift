@preconcurrency import AVFoundation
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

final class TestLibrarySandbox {
    let baseDirectory: URL

    init() {
        baseDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MuseAmpTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: baseDirectory,
            withIntermediateDirectories: true,
            attributes: nil,
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: baseDirectory)
    }

    func makeEnvironment() -> AppEnvironment {
        AppEnvironment(baseDirectory: baseDirectory)
    }

    func makeDatabase(
        inspectAudioFile: (@Sendable (URL) async throws -> AudioFileInspection)? = nil,
    ) throws -> MusicLibraryDatabase {
        let paths = LibraryPaths(baseDirectory: baseDirectory)
        try paths.ensureDirectoriesExist()
        let inspect: @Sendable (URL) async throws -> AudioFileInspection = inspectAudioFile ?? { url in
            let trackID = url.deletingPathExtension().lastPathComponent
            let albumID = url.deletingLastPathComponent().lastPathComponent.nilIfEmpty ?? "unknown"
            return AudioFileInspection(
                metadata: ImportedTrackMetadata(
                    trackID: trackID,
                    albumID: albumID,
                    title: trackID,
                    artistName: "Artist",
                    albumTitle: albumID,
                    sourceKind: .unknown,
                ),
                embeddedArtwork: nil,
            )
        }
        let manager = DatabaseManager(
            baseDirectory: baseDirectory,
            dependencies: RuntimeDependencies(inspectAudioFile: inspect),
            logSink: nil,
        )
        try manager.initializeSynchronously()
        return MusicLibraryDatabase(databaseManager: manager, paths: paths)
    }

    func makePlaylistStore() throws -> PlaylistStore {
        let database = try makeDatabase()
        return PlaylistStore(database: database)
    }
}

func makeMockTrack(
    trackID: String = "track-1",
    relativePath: String = "Artist/Album/Track 1.m4a",
    title: String = "Track 1",
    artistName: String = "Artist",
    albumTitle: String = "Album",
    fileSizeBytes: Int64 = 1024,
) -> AudioTrackRecord {
    AudioTrackRecord(
        trackID: trackID,
        albumID: "album-1",
        fileExtension: "m4a",
        relativePath: relativePath,
        fileSizeBytes: fileSizeBytes,
        fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
        durationSeconds: 213,
        title: title,
        artistName: artistName,
        albumTitle: albumTitle,
        albumArtistName: artistName,
        trackNumber: 1,
        discNumber: 1,
        genreName: "Pop",
        composerName: "Composer",
        releaseDate: "2024-01-01",
        hasEmbeddedLyrics: true,
        hasEmbeddedArtwork: true,
        sourceKind: .unknown,
        createdAt: Date(),
        updatedAt: Date(),
    )
}

extension TestLibrarySandbox {
    func makeIncomingAudioFile(
        name: String = "\(UUID().uuidString).m4a",
        size: Int = 16,
    ) throws -> URL {
        let url = baseDirectory.appendingPathComponent(name, isDirectory: false)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        if url.pathExtension.lowercased() == "m4a" {
            try makeSilentM4A(at: url)
        } else {
            try Data(repeating: 0xAB, count: max(size, 1)).write(to: url, options: .atomic)
        }
        return url
    }

    @discardableResult
    func ingestTrack(
        _ track: AudioTrackRecord,
        into database: MusicLibraryDatabase,
    ) async throws -> AudioTrackRecord {
        let incomingURL = try makeIncomingAudioFile(
            name:
            "\(track.trackID).\(URL(fileURLWithPath: track.relativePath).pathExtension.nilIfEmpty ?? "m4a")",
            size: Int(max(track.fileSizeBytes, 1)),
        )
        let metadata = ImportedTrackMetadata(
            trackID: track.trackID,
            albumID: track.albumID,
            title: track.title,
            artistName: track.artistName,
            albumTitle: track.albumTitle,
            albumArtistName: track.albumArtistName,
            durationSeconds: track.durationSeconds,
            trackNumber: track.trackNumber,
            discNumber: track.discNumber,
            genreName: track.genreName,
            composerName: track.composerName,
            releaseDate: track.releaseDate,
            lyrics: nil,
            sourceKind: .unknown,
        )
        return try await database.ingestAudioFile(url: incomingURL, metadata: metadata)
    }

    private func makeSilentM4A(at url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64000,
        ]
        let sourceFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        // Two seconds: ingest validation requires a duration strictly above 1s.
        let frameCount: AVAudioFrameCount = 88200
        let pcmBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount)!
        pcmBuffer.frameLength = frameCount

        let audioFile = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false,
        )
        try audioFile.write(from: pcmBuffer)
    }
}

func makeMockDownloadRecord(
    id: String = "download-1",
    title: String = "Track 1",
    state: DownloadJobStatus = .queued,
    progress: Double = 0,
) -> DownloadJob {
    DownloadJob(
        jobID: id,
        trackID: "track-1",
        albumID: "album-1",
        targetRelativePath: "Artist/Album/Track 1.m4a",
        sourceURL: "https://example.com/audio.m4a",
        title: title,
        artistName: "Artist",
        albumTitle: "Album",
        artworkURL: "https://example.com/artwork.jpg",
        status: state,
        progress: progress,
        retryCount: 0,
        errorMessage: nil,
        createdAt: Date(),
        updatedAt: Date(),
    )
}

func makeMockPlaylistEntry(
    trackID: String,
    title: String,
) -> PlaylistEntry {
    PlaylistEntry(
        trackID: trackID,
        title: title,
        artistName: "Artist",
        artworkURL: "https://example.com/\(trackID).jpg",
    )
}

func sendDatabaseCommand(
    _ database: MusicLibraryDatabase,
    _ command: LibraryCommand,
) async throws -> LibraryCommandResult {
    try await database.databaseManager.send(command)
}

extension MusicLibraryDatabase {
    func createPlaylist(name: String) async throws -> MuseAmpDatabaseKit.Playlist {
        let result = try await sendDatabaseCommand(self, .createPlaylist(name: name))
        guard case let .createdPlaylist(playlist) = result else {
            throw NSError(domain: "TestSupport", code: 1)
        }
        return playlist
    }

    func fetchPlaylists() throws -> [MuseAmpDatabaseKit.Playlist] {
        try databaseManager.fetchPlaylists()
    }

    func fetchPlaylist(id: UUID) throws -> MuseAmpDatabaseKit.Playlist? {
        try databaseManager.fetchPlaylist(id: id)
    }

    func renamePlaylist(id: UUID, name: String) async throws {
        _ = try await sendDatabaseCommand(self, .renamePlaylist(id: id, name: name))
    }

    func deletePlaylist(id: UUID) async throws {
        _ = try await sendDatabaseCommand(self, .deletePlaylist(id: id))
    }

    func addEntry(_ entry: PlaylistEntry, to playlistID: UUID) async throws {
        _ = try await sendDatabaseCommand(
            self,
            .addPlaylistEntry(entry, playlistID: playlistID),
        )
    }

    func moveSong(in playlistID: UUID, from source: Int, to destination: Int) async throws {
        _ = try await sendDatabaseCommand(
            self,
            .movePlaylistEntry(playlistID: playlistID, from: source, to: destination),
        )
    }

    func removeSong(at index: Int, from playlistID: UUID) async throws {
        _ = try await sendDatabaseCommand(
            self,
            .removePlaylistEntry(index: index, playlistID: playlistID),
        )
    }

    func updateSongLyrics(_ lyrics: String, trackID: String, playlistID: UUID) async throws {
        _ = try await sendDatabaseCommand(
            self,
            .updateEntryLyrics(lyrics: lyrics, trackID: trackID, playlistID: playlistID),
        )
    }

    func playlistItemCount(for playlistID: UUID) throws -> Int {
        try fetchPlaylist(id: playlistID)?.entries.count ?? 0
    }
}

/// Gives each test a long export hang limit. These tests check what a
/// metadata rewrite writes, not when it gives up, and on a loaded CI runner
/// the first rewrite of a process alone can take most of the app's 30 s.
nonisolated struct LongExportTimeout: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool {
        true
    }

    func provideScope(
        for _: Test,
        testCase _: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void,
    ) async throws {
        try await DownloadArtworkProcessor.exportTimeoutScope.withValue(300) {
            try await function()
        }
    }
}

extension Trait where Self == LongExportTimeout {
    nonisolated static var longExportTimeout: Self {
        Self()
    }
}
