@preconcurrency import AVFoundation
import Dispatch
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import os
import Testing

@Suite(.serialized, .longExportTimeout)
struct ExportMetadataProcessorTests {
    private func makeSilentM4A(at url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64000,
        ]
        let sourceFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        // Two seconds: import validation requires a duration strictly above 1s.
        let frameCount: AVAudioFrameCount = 88200
        let pcmBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount)!
        pcmBuffer.frameLength = frameCount

        let audioFile = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try audioFile.write(from: pcmBuffer)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExportMetadataTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func readMetadata(from url: URL) async throws -> [AVMetadataItem] {
        let asset = AVURLAsset(url: url)
        return try await asset.load(.metadata)
    }

    private func stringValue(of item: AVMetadataItem) async -> String? {
        try? await item.load(.stringValue)
    }

    private func isComment(_ item: AVMetadataItem) -> Bool {
        item.identifier == .iTunesMetadataUserComment
            || AVMetadataHelper.matches(item, tokens: ["comment"])
    }

    private func isLyrics(_ item: AVMetadataItem) -> Bool {
        item.identifier == .iTunesMetadataLyrics
            || AVMetadataHelper.matches(item, tokens: ["lyrics"])
    }

    private func readTrackRecord(at fileURL: URL) async throws -> AudioTrackRecord {
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        return try await EmbeddedMetadataReader().makeTrackRecord(
            fileURL: fileURL,
            relativePath: "2002/\(fileURL.lastPathComponent)",
            trackID: fileURL.deletingPathExtension().lastPathComponent,
            albumID: "2002",
            fileSize: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            modifiedAt: attributes[.modificationDate] as? Date ?? .init(),
        )
    }

    private func albumArtistInfo(_ albumArtistName: String?) -> ExportMetadataProcessor.ExportInfo {
        var info = ExportMetadataProcessor.ExportInfo(
            trackID: "1001",
            albumID: "2002",
            artworkURL: nil,
            lyrics: nil,
            title: "Example Two",
            artistName: "Artist A, Artist B",
            albumName: "Example Album",
        )
        info.albumArtistName = albumArtistName
        return info
    }

    // MARK: - Tests

    @Test
    func `album artist written on export is read back as the album artist`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("1001.m4a")
        try makeSilentM4A(at: fileURL)

        try await ExportMetadataProcessor.embedExportMetadata(albumArtistInfo("Artist A"), into: fileURL)

        let metadata = try await readMetadata(from: fileURL)
        let albumArtistItems = metadata.filter { $0.identifier == .iTunesMetadataAlbumArtist }
        #expect(albumArtistItems.count == 1)
        let record = try await readTrackRecord(at: fileURL)
        #expect(record.albumArtistName == "Artist A")
        #expect(record.artistName == "Artist A, Artist B")
    }

    @Test
    func `track and disc numbers written on export are read back`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("1001.m4a")
        try makeSilentM4A(at: fileURL)

        var info = albumArtistInfo(nil)
        info.trackNumber = 3
        info.discNumber = 2
        try await ExportMetadataProcessor.embedExportMetadata(info, into: fileURL)

        let metadata = try await readMetadata(from: fileURL)
        #expect(metadata.filter { $0.identifier == .iTunesMetadataTrackNumber }.count == 1)
        #expect(metadata.filter { $0.identifier == .iTunesMetadataDiscNumber }.count == 1)
        let record = try await readTrackRecord(at: fileURL)
        #expect(record.trackNumber == 3)
        #expect(record.discNumber == 2)
    }

    @Test
    func `export keeps the file's track and disc numbers`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("1001.m4a")
        try makeSilentM4A(at: fileURL)

        var first = albumArtistInfo(nil)
        first.trackNumber = 3
        first.discNumber = 1
        try await ExportMetadataProcessor.embedExportMetadata(first, into: fileURL)
        // A second embed, as a LAN transfer or share does, without numbers or
        // with different ones, leaves the atoms the file already has.
        try await ExportMetadataProcessor.embedExportMetadata(albumArtistInfo("Artist A"), into: fileURL)
        var conflicting = albumArtistInfo(nil)
        conflicting.trackNumber = 9
        try await ExportMetadataProcessor.embedExportMetadata(conflicting, into: fileURL)

        let metadata = try await readMetadata(from: fileURL)
        #expect(metadata.filter { $0.identifier == .iTunesMetadataTrackNumber }.count == 1)
        let record = try await readTrackRecord(at: fileURL)
        #expect(record.trackNumber == 3)
        #expect(record.discNumber == 1)
        #expect(record.albumArtistName == "Artist A")
    }

    @Test
    func `export keeps the file's album artist unless it writes a new one`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("1001.m4a")
        try makeSilentM4A(at: fileURL)

        try await ExportMetadataProcessor.embedExportMetadata(albumArtistInfo("Original"), into: fileURL)
        try await ExportMetadataProcessor.embedExportMetadata(albumArtistInfo(nil), into: fileURL)
        #expect(try await readTrackRecord(at: fileURL).albumArtistName == "Original")

        try await ExportMetadataProcessor.embedExportMetadata(albumArtistInfo("Replacement"), into: fileURL)
        let metadata = try await readMetadata(from: fileURL)
        #expect(metadata.filter { $0.identifier == .iTunesMetadataAlbumArtist }.count == 1)
        #expect(try await readTrackRecord(at: fileURL).albumArtistName == "Replacement")
    }

    @Test
    func `embeds title, artist, and album metadata`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("test.m4a")
        try makeSilentM4A(at: fileURL)

        let info = ExportMetadataProcessor.ExportInfo(
            trackID: "track-42",
            albumID: "album-7",
            artworkURL: URL(string: "https://example.com/art.jpg"),
            lyrics: "Hello world lyrics",
            title: "One",
            artistName: "Ed Sheeran",
            albumName: "Multiply",
        )
        try await ExportMetadataProcessor.embedExportMetadata(info, into: fileURL)

        let metadata = try await readMetadata(from: fileURL)

        let titles = metadata.filter {
            $0.identifier == .commonIdentifierTitle || $0.identifier == .iTunesMetadataSongName
        }
        #expect(!titles.isEmpty, "Expected title metadata")
        for item in titles {
            let value = await stringValue(of: item)
            #expect(value == "One")
        }

        let artists = metadata.filter {
            $0.identifier == .commonIdentifierArtist || $0.identifier == .iTunesMetadataArtist
        }
        #expect(!artists.isEmpty, "Expected artist metadata")
        for item in artists {
            let value = await stringValue(of: item)
            #expect(value == "Ed Sheeran")
        }

        let albums = metadata.filter {
            $0.identifier == .commonIdentifierAlbumName || $0.identifier == .iTunesMetadataAlbum
        }
        #expect(!albums.isEmpty, "Expected album metadata")
        for item in albums {
            let value = await stringValue(of: item)
            #expect(value == "Multiply")
        }
    }

    @Test
    func `embeds JSON comment with trackID, albumID, artworkURL`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("test.m4a")
        try makeSilentM4A(at: fileURL)

        let info = ExportMetadataProcessor.ExportInfo(
            trackID: "track-42",
            albumID: "album-7",
            artworkURL: URL(string: "https://example.com/art.jpg"),
            lyrics: nil,
            title: "Test",
            artistName: "Artist",
            albumName: nil,
        )
        try await ExportMetadataProcessor.embedExportMetadata(info, into: fileURL)

        let metadata = try await readMetadata(from: fileURL)
        let comment = try #require(metadata.filter { isComment($0) }.first, "Expected comment metadata")

        let commentString = await stringValue(of: comment)
        let data = commentString?.data(using: .utf8)
        let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        #expect(json?["v"] as? Int == 1)
        #expect(json?["trackID"] as? String == "track-42")
        #expect(json?["albumID"] as? String == "album-7")
        #expect(json?["artworkURL"] as? String == "https://example.com/art.jpg")
    }

    @Test
    func `embeds lyrics when provided`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("test.m4a")
        try makeSilentM4A(at: fileURL)

        let lyrics = "[00:01.00]First line\n[00:05.00]Second line"
        let info = ExportMetadataProcessor.ExportInfo(
            trackID: "track-1",
            albumID: nil,
            artworkURL: nil,
            lyrics: lyrics,
            title: "Song",
            artistName: "Artist",
            albumName: nil,
        )
        try await ExportMetadataProcessor.embedExportMetadata(info, into: fileURL)

        let metadata = try await readMetadata(from: fileURL)
        let lyricsItem = try #require(metadata.filter { isLyrics($0) }.first, "Expected lyrics metadata")

        let value = await stringValue(of: lyricsItem)
        #expect(value == lyrics)
    }

    @Test
    func `omits lyrics metadata when lyrics is nil`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("test.m4a")
        try makeSilentM4A(at: fileURL)

        let info = ExportMetadataProcessor.ExportInfo(
            trackID: "track-1",
            albumID: nil,
            artworkURL: nil,
            lyrics: nil,
            title: "Song",
            artistName: "Artist",
            albumName: nil,
        )
        try await ExportMetadataProcessor.embedExportMetadata(info, into: fileURL)

        let metadata = try await readMetadata(from: fileURL)
        let lyricsItems = metadata.filter { isLyrics($0) }
        #expect(lyricsItems.isEmpty, "Expected no lyrics metadata when nil")
    }

    @Test
    func `omits albumID and artworkURL from JSON when nil`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("test.m4a")
        try makeSilentM4A(at: fileURL)

        let info = ExportMetadataProcessor.ExportInfo(
            trackID: "track-99",
            albumID: nil,
            artworkURL: nil,
            lyrics: nil,
            title: "Song",
            artistName: "Artist",
            albumName: nil,
        )
        try await ExportMetadataProcessor.embedExportMetadata(info, into: fileURL)

        let metadata = try await readMetadata(from: fileURL)
        let comment = try #require(metadata.filter { isComment($0) }.first, "Expected comment metadata")

        let commentString = await stringValue(of: comment)
        let data = commentString?.data(using: .utf8)
        let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        #expect(json?["trackID"] as? String == "track-99")
        #expect(json?["albumID"] == nil)
        #expect(json?["artworkURL"] == nil)
    }

    @Test
    func `minimal init embeds only trackID and albumID in JSON comment`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("test.m4a")
        try makeSilentM4A(at: fileURL)

        let info = ExportMetadataProcessor.ExportInfo(trackID: "track-55", albumID: "album-12")
        try await ExportMetadataProcessor.embedExportMetadata(info, into: fileURL)

        let metadata = try await readMetadata(from: fileURL)

        let comment = try #require(metadata.filter { isComment($0) }.first, "Expected comment metadata")
        let commentString = await stringValue(of: comment)
        let data = commentString?.data(using: .utf8)
        let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        #expect(json?["v"] as? Int == 1)
        #expect(json?["trackID"] as? String == "track-55")
        #expect(json?["albumID"] as? String == "album-12")
        #expect(json?["artworkURL"] == nil)

        let lyricsItems = metadata.filter { isLyrics($0) }
        #expect(lyricsItems.isEmpty, "Expected no lyrics with minimal init")

        let titles = metadata.filter {
            $0.identifier == .commonIdentifierTitle || $0.identifier == .iTunesMetadataSongName
        }
        #expect(titles.isEmpty, "Expected no title with minimal init")
    }

    @Test
    func `verifyEmbeddedMetadata passes after successful embed with valid catalog IDs`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("test.m4a")
        try makeSilentM4A(at: fileURL)

        let info = ExportMetadataProcessor.ExportInfo(
            trackID: "1692905594",
            albumID: "1692905593",
            artworkURL: URL(string: "https://example.com/art.jpg"),
            lyrics: nil,
            title: "Test Song",
            artistName: "Test Artist",
            albumName: "Test Album",
        )
        try await ExportMetadataProcessor.embedExportMetadata(info, into: fileURL)
        try await ExportMetadataProcessor.verifyEmbeddedMetadata(in: fileURL, expectedTrackID: "1692905594")
    }

    @Test
    func `verifyEmbeddedMetadata fails for file without comment metadata`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("test.m4a")
        try makeSilentM4A(at: fileURL)

        await #expect(throws: (any Error).self) {
            try await ExportMetadataProcessor.verifyEmbeddedMetadata(in: fileURL, expectedTrackID: "1234567890")
        }
    }

    @Test
    func `throws fileUnreadable for nonexistent file`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingURL = dir.appendingPathComponent("does_not_exist.m4a")
        let info = ExportMetadataProcessor.ExportInfo(trackID: "track-1", albumID: nil)

        await #expect(throws: (any Error).self) {
            try await ExportMetadataProcessor.embedExportMetadata(info, into: missingURL)
        }
    }

    @Test
    func `throws fileUnreadable for non-audio file`() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let textURL = dir.appendingPathComponent("not_audio.m4a")
        try Data("not an audio file".utf8).write(to: textURL)

        let info = ExportMetadataProcessor.ExportInfo(trackID: "track-1", albumID: nil)

        await #expect(throws: (any Error).self) {
            try await ExportMetadataProcessor.embedExportMetadata(info, into: textURL)
        }
    }

    @MainActor
    @Test
    func `import creates local track without retaining completed download job`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let paths = database.paths
        let downloadStore = DownloadStore(database: database, paths: paths)
        let metadataReader = EmbeddedMetadataReader()
        let importer = AudioFileImporter(
            paths: paths,
            database: database,
            metadataReader: metadataReader,
        )

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("imported-track.m4a")
        try makeSilentM4A(at: fileURL)

        let trackID = "1234567890"
        let albumID = "9876543210"
        let artworkURL = try #require(URL(string: "https://example.com/artwork.jpg"))
        let info = ExportMetadataProcessor.ExportInfo(
            trackID: trackID,
            albumID: albumID,
            artworkURL: artworkURL,
            lyrics: nil,
            title: "Imported Song",
            artistName: "Imported Artist",
            albumName: "Imported Album",
        )
        try await ExportMetadataProcessor.embedExportMetadata(info, into: fileURL)

        try Data([0xFF, 0xD8, 0xFF]).write(to: paths.artworkCacheURL(for: trackID))

        let result = await importer.importFiles(urls: [fileURL])

        #expect(result.succeeded == 1)
        #expect(result.duplicates == 0)
        #expect(result.noMetadata == 0)
        #expect(result.errors == 0)

        let relativePath = "\(albumID)/\(trackID).m4a"
        #expect(try database.databaseManager.allDownloads().first(where: { $0.trackID == trackID }) == nil)
        #expect(downloadStore.record(trackID: trackID) == nil)
        #expect(downloadStore.isDownloaded(trackID: trackID))

        let importedTrack = try #require(try database.track(byID: trackID))
        #expect(importedTrack.relativePath == relativePath)
        #expect(importedTrack.albumID == albumID)
        #expect(importedTrack.title == "Imported Song")
        #expect(importedTrack.artistName == "Imported Artist")
        #expect(importedTrack.albumTitle == "Imported Album")
    }
}

struct DownloadArtworkProcessorTimeoutTests {
    /// Asserts the timeout does not wait for the work, rather than a
    /// wall-clock bound: on a loaded CI runner the utility-QoS timer itself
    /// can start seconds late. The flag is read after the test resumes, and
    /// on a starved runner that resume has come more than 5 s after the
    /// timeout, so the work runs far longer than any such delay.
    @Test
    func `overall timeout returns promptly for non-cooperative work`() async {
        let workFinished = OSAllocatedUnfairLock(initialState: false)

        do {
            try await DownloadArtworkProcessor.withOverallTimeout(seconds: 0.05) {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global(qos: .utility).async {
                        Thread.sleep(forTimeInterval: 60)
                        workFinished.withLock { $0 = true }
                        continuation.resume()
                    }
                }
            }
            Issue.record("Expected timeout")
        } catch DownloadArtworkProcessor.ProcessingError.exportTimedOut {
            #expect(!workFinished.withLock { $0 })
        } catch {
            Issue.record("Expected a timeout, got \(error)")
        }
    }

    @Test
    func `export timeout firing off the main queue reports a timeout`() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExportTimeoutTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appendingPathComponent("source.m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100.0,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64000,
        ]
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88200))
        buffer.frameLength = 88200
        // Scoped so the file is closed and finalized before the export reads
        // it; an unfinished file makes the export fail before the timer fires.
        do {
            let audioFile = try AVAudioFile(
                forWriting: sourceURL,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false,
            )
            try audioFile.write(from: buffer)
        }

        let exportSession = try #require(AVAssetExportSession(
            asset: AVURLAsset(url: sourceURL),
            presetName: AVAssetExportPresetPassthrough,
        ))
        exportSession.outputURL = dir.appendingPathComponent("output.m4a")
        exportSession.outputFileType = .m4a

        // The timer fires on a global queue long before the export can finish.
        do {
            try await DownloadArtworkProcessor.export(exportSession, timeout: 0.000_001)
            Issue.record("Expected the export to time out")
        } catch DownloadArtworkProcessor.ProcessingError.exportTimedOut {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
