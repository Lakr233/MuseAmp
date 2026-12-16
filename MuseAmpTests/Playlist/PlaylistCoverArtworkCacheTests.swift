import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

@Suite(.serialized)
struct PlaylistCoverArtworkCacheTests {
    private let cacheDirectory: URL
    private let artworkDirectory: URL
    private let cache: PlaylistCoverArtworkCache

    init() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("CoverArtworkCacheTests-\(UUID().uuidString)", isDirectory: true)
        cacheDirectory = base.appendingPathComponent("Cache", isDirectory: true)
        artworkDirectory = base.appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
        cache = PlaylistCoverArtworkCache(directory: cacheDirectory)
    }

    // MARK: - Helpers

    private func makePlaylist(songCount: Int, artworkPrefix _: String = "art") -> Playlist {
        let entries = (0 ..< songCount).map { index in
            PlaylistEntry(
                trackID: "track-\(index)",
                title: "Song \(index)",
                artistName: "Artist \(index)",
                albumID: "album-\(index)",
                artworkURL: nil,
            )
        }
        return Playlist(
            id: UUID(),
            name: "Test Playlist",
            entries: entries,
            createdAt: Date(),
            updatedAt: Date(),
        )
    }

    @discardableResult
    private func writeTestArtwork(for trackID: String, color: UIColor? = nil) throws -> URL {
        let url = artworkDirectory.appendingPathComponent("\(trackID).jpg", isDirectory: false)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10))
        let image = renderer.image { context in
            (color ?? UIColor(
                red: CGFloat.random(in: 0 ... 1),
                green: CGFloat.random(in: 0 ... 1),
                blue: CGFloat.random(in: 0 ... 1),
                alpha: 1,
            )).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }
        try image.jpegData(compressionQuality: 0.8)?.write(to: url, options: .atomic)
        return url
    }

    private static func makeLocalArtworkResolver(
        artworkDirectory: URL,
    ) -> @Sendable (PlaylistEntry, Int, Int) -> URL? {
        { entry, _, _ in
            let url = artworkDirectory.appendingPathComponent("\(entry.trackID).jpg", isDirectory: false)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    private func diskCacheFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: cacheDirectory.path) else {
            return []
        }
        return try FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: nil,
        )
    }

    // MARK: - Tests

    @Test
    func `Generated image has correct dimensions`() async throws {
        let playlist = makePlaylist(songCount: 4)
        let localArtworkResolver = Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory)
        for entry in playlist.songs {
            try writeTestArtwork(for: entry.trackID)
        }

        let image = try #require(await cache.image(
            for: playlist,
            sideLength: 100,
            scale: 1,
            urlResolver: localArtworkResolver,
        ))

        #expect(image.size.width == 100)
        #expect(image.size.height == 100)
    }

    @Test
    func `Generated image is cached to disk`() async throws {
        let playlist = makePlaylist(songCount: 1)
        let localArtworkResolver = Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory)
        try writeTestArtwork(for: "track-0")

        _ = await cache.image(
            for: playlist,
            sideLength: 50,
            scale: 1,
            urlResolver: localArtworkResolver,
        )

        let files = try diskCacheFiles().filter { $0.pathExtension == "png" }
        #expect(files.count == 1)
    }

    @Test
    func `Invalidate cache removes disk files for playlist`() async throws {
        let playlist = makePlaylist(songCount: 1)
        let localArtworkResolver = Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory)
        try writeTestArtwork(for: "track-0")

        _ = await cache.image(
            for: playlist,
            sideLength: 50,
            scale: 1,
            urlResolver: localArtworkResolver,
        )

        let filesBefore = try diskCacheFiles().filter { $0.pathExtension == "png" }
        #expect(filesBefore.count == 1)

        await cache.invalidateCache(for: playlist)

        let filesAfter = try diskCacheFiles().filter { $0.pathExtension == "png" }
        #expect(filesAfter.isEmpty)
    }

    @Test
    func `Invalidate cache does not remove files for other playlists`() async throws {
        let playlist1 = makePlaylist(songCount: 1)
        let playlist2 = makePlaylist(songCount: 1)
        let localArtworkResolver = Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory)
        try writeTestArtwork(for: "track-0")

        _ = await cache.image(for: playlist1, sideLength: 50, scale: 1, urlResolver: localArtworkResolver)
        _ = await cache.image(for: playlist2, sideLength: 50, scale: 1, urlResolver: localArtworkResolver)

        let filesBefore = try diskCacheFiles().filter { $0.pathExtension == "png" }
        #expect(filesBefore.count == 2)

        await cache.invalidateCache(for: playlist1)

        let filesAfter = try diskCacheFiles().filter { $0.pathExtension == "png" }
        #expect(filesAfter.count == 1)
    }

    @Test
    func `Shuffled flag skips disk cache and regenerates`() async throws {
        let playlist = makePlaylist(songCount: 1)
        try writeTestArtwork(for: "track-0")

        let resolver = Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory)

        let first = await cache.image(for: playlist, sideLength: 50, scale: 1, urlResolver: resolver)
        let second = await cache.image(for: playlist, sideLength: 50, scale: 1, urlResolver: resolver)
        #expect(first != nil)
        #expect(second === first) // served from cache

        let shuffled = await cache.image(for: playlist, sideLength: 50, scale: 1, shuffled: true, urlResolver: resolver)
        #expect(shuffled !== first) // regenerated
    }

    @Test
    func `Resolver receives full PlaylistEntry with trackID`() async throws {
        let playlist = makePlaylist(songCount: 4)
        for entry in playlist.songs {
            try writeTestArtwork(for: entry.trackID)
        }

        let collector = TrackIDCollector()
        let trackingResolver: @Sendable (PlaylistEntry, Int, Int) -> URL? = { [artworkDirectory] entry, _, _ in
            collector.append(entry.trackID)
            let url = artworkDirectory.appendingPathComponent("\(entry.trackID).jpg", isDirectory: false)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }

        _ = await cache.image(for: playlist, sideLength: 50, scale: 1, urlResolver: trackingResolver)

        let receivedTrackIDs = collector.values
        #expect(receivedTrackIDs.contains("track-0"))
        #expect(receivedTrackIDs.contains("track-1"))
        #expect(receivedTrackIDs.contains("track-2"))
        #expect(receivedTrackIDs.contains("track-3"))
    }

    @Test
    func `Playlist without artwork has no cover and stores nothing`() async throws {
        let playlist = makePlaylist(songCount: 4)
        let localArtworkResolver = Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory)
        // No artwork files written — resolver returns nil for all

        let image = await cache.image(for: playlist, sideLength: 100, scale: 1, urlResolver: localArtworkResolver)

        #expect(image == nil)
        let storedFiles = try diskCacheFiles()
        #expect(storedFiles.isEmpty)
    }

    @Test
    func `Empty playlist has no cover`() async {
        let playlist = makePlaylist(songCount: 0)
        let localArtworkResolver = Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory)

        let image = await cache.image(for: playlist, sideLength: 100, scale: 1, urlResolver: localArtworkResolver)

        #expect(image == nil)
    }

    // MARK: - Covers that were rendered too early

    @Test
    func `Cover appears once the songs' artwork is there`() async throws {
        let playlist = makePlaylist(songCount: 1)
        let resolver = Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory)
        _ = await cache.image(for: playlist, sideLength: 20, scale: 1, urlResolver: resolver)

        try writeTestArtwork(for: "track-0", color: .red)

        let image = try #require(await cache.image(for: playlist, sideLength: 20, scale: 1, urlResolver: resolver))
        #expect(image.isRed())
    }

    @Test
    func `Blank cover stored by an earlier version is removed and rendered again`() async throws {
        let playlist = makePlaylist(songCount: 1)
        try writeTestArtwork(for: "track-0", color: .red)
        let timestamp = Int((playlist.updatedAt.timeIntervalSince1970 * 1000).rounded())
        let blankFile = cacheDirectory.appendingPathComponent("v3-\(playlist.id.uuidString)-\(timestamp)-1-20.png")
        let blank = UIImage.solid(.systemGray5)
        try #require(blank.pngData()).write(to: blankFile)

        let image = try #require(await cache.image(
            for: playlist,
            sideLength: 20,
            scale: 1,
            urlResolver: Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory),
        ))

        #expect(image.isRed())
        #expect(!FileManager.default.fileExists(atPath: blankFile.path))
    }

    @Test
    func `Cover follows artwork that is replaced at the same path`() async throws {
        let playlist = makePlaylist(songCount: 1)
        let resolver = Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory)
        try writeTestArtwork(for: "track-0", color: .blue)
        _ = await cache.image(for: playlist, sideLength: 20, scale: 1, urlResolver: resolver)

        try writeTestArtwork(for: "track-0", color: .red)

        let image = try #require(await cache.image(for: playlist, sideLength: 20, scale: 1, urlResolver: resolver))
        #expect(image.isRed())
        let files = try diskCacheFiles()
        #expect(files.count == 1)
    }

    @Test
    func `Songs without artwork leave no hole in the cover`() async throws {
        let playlist = makePlaylist(songCount: 4)
        try writeTestArtwork(for: "track-3", color: .red)

        let image = try #require(await cache.image(
            for: playlist,
            sideLength: 20,
            scale: 1,
            urlResolver: Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory),
        ))

        for point in [CGPoint(x: 5, y: 5), CGPoint(x: 15, y: 5), CGPoint(x: 5, y: 15), CGPoint(x: 15, y: 15)] {
            #expect(image.isRed(at: point))
        }
    }

    @Test
    func `Cover with artwork that failed to load is not stored and is tried again`() async throws {
        let cache = PlaylistCoverArtworkCache(directory: cacheDirectory, incompleteCoverLifetime: .zero)
        let playlist = makePlaylist(songCount: 4)
        for trackID in ["track-0", "track-1", "track-2"] {
            try writeTestArtwork(for: trackID, color: .blue)
        }
        let resolver: @Sendable (PlaylistEntry, Int, Int) -> URL? = { [artworkDirectory] entry, _, _ in
            artworkDirectory.appendingPathComponent("\(entry.trackID).jpg", isDirectory: false)
        }

        let incomplete = await cache.image(for: playlist, sideLength: 20, scale: 1, urlResolver: resolver)
        #expect(incomplete != nil)
        let storedFiles = try diskCacheFiles()
        #expect(storedFiles.isEmpty)

        try writeTestArtwork(for: "track-3", color: .red)

        let complete = try #require(await cache.image(for: playlist, sideLength: 20, scale: 1, urlResolver: resolver))
        #expect(complete.isRed(at: CGPoint(x: 15, y: 15)))
        let files = try diskCacheFiles()
        #expect(files.count == 1)
    }

    @Test
    func `Latest cover is available at once for the size it was made for`() async throws {
        let playlist = makePlaylist(songCount: 1)
        try writeTestArtwork(for: "track-0")
        #expect(cache.latestImage(for: playlist, sideLength: 20, scale: 1) == nil)

        let image = await cache.image(
            for: playlist,
            sideLength: 20,
            scale: 1,
            urlResolver: Self.makeLocalArtworkResolver(artworkDirectory: artworkDirectory),
        )

        #expect(image != nil)
        #expect(cache.latestImage(for: playlist, sideLength: 20, scale: 1) === image)
        #expect(cache.latestImage(for: playlist, sideLength: 40, scale: 1) == nil)
    }
}

// MARK: - Thread-safe test helpers

private final nonisolated class TrackIDCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [String] = []

    func append(_ id: String) {
        lock.withLock { _values.append(id) }
    }

    var values: [String] {
        lock.withLock { _values }
    }
}
