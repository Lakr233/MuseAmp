//
//  PlaylistCoverArtworkCache.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import CryptoKit
import Kingfisher
import LRUCache
import MuseAmpDatabaseKit
import UIKit

/// Renders playlist covers: a square grid of the artwork of the playlist's
/// songs.
///
/// A cover is stored under the artwork it was made from, so it is rendered
/// again as soon as a song in it gets its first artwork or a new one. Covers
/// with artwork that failed to load are kept for a short while only.
actor PlaylistCoverArtworkCache {
    private nonisolated struct Cover {
        let image: UIImage
        let isComplete: Bool
        let renderedAt: ContinuousClock.Instant
    }

    fileprivate nonisolated struct Tile {
        let identity: String
        let url: URL
    }

    private static let keyVersion = "v4"
    private static let maximumTileCount = 64

    private let directory: URL
    private let incompleteCoverLifetime: Duration
    private let memoryCache = LRUCache<String, Cover>(countLimit: 512)
    private nonisolated let latestImages = LRUCache<String, UIImage>(countLimit: 512)
    private var hasRemovedOutdatedFiles = false

    init(directory: URL? = nil, incompleteCoverLifetime: Duration = .seconds(30)) {
        let cachesDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.directory = directory
            ?? cachesDirectory.appendingPathComponent("PlaylistCoverArtworkCache", isDirectory: true)
        self.incompleteCoverLifetime = incompleteCoverLifetime
    }

    /// The cover this playlist last had at this size, for showing something
    /// right away while `image` checks whether it is still current.
    nonisolated func latestImage(for playlist: Playlist, sideLength: CGFloat, scale: CGFloat) -> UIImage? {
        latestImages.value(forKey: Self.sizeKey(for: playlist, sidePixels: Self.sidePixels(sideLength, scale)))
    }

    func invalidateCache(for playlist: Playlist) {
        let prefix = Self.playlistKey(for: playlist)
        for key in Array(memoryCache.keys) where key.hasPrefix(prefix) {
            memoryCache.removeValue(forKey: key)
        }
        removeFiles { $0.hasPrefix(prefix) }
        AppLog.info(self, "playlist cover cache invalidated playlistID=\(playlist.id)")
    }

    /// Returns nil when no song in the playlist has artwork, or none of it
    /// could be loaded; the caller shows its placeholder.
    func image(
        for playlist: Playlist,
        sideLength: CGFloat,
        scale: CGFloat,
        shuffled: Bool = false,
        urlResolver: @Sendable @escaping (PlaylistEntry, Int, Int) -> URL?,
    ) async -> UIImage? {
        removeOutdatedFilesIfNeeded()

        let sidePixels = Self.sidePixels(sideLength, scale)
        let sizeKey = Self.sizeKey(for: playlist, sidePixels: sidePixels)
        let tiles = Self.tiles(
            from: shuffled ? playlist.songs.shuffled() : playlist.songs,
            sidePixels: sidePixels,
            urlResolver: urlResolver,
        )
        guard !tiles.isEmpty else {
            AppLog.verbose(self, "playlist cover cache has no artwork to render playlistID=\(playlist.id)")
            latestImages.removeValue(forKey: sizeKey)
            return nil
        }

        // A shuffled cover stands in for the ordinary one from then on.
        let orderedTiles = shuffled
            ? Self.tiles(from: playlist.songs, sidePixels: sidePixels, urlResolver: urlResolver)
            : tiles
        let cacheKey = sizeKey + Self.fingerprint(of: orderedTiles)
        let fileURL = directory.appendingPathComponent(cacheKey).appendingPathExtension("png")

        if !shuffled, let image = cachedImage(forKey: cacheKey, fileURL: fileURL) {
            latestImages.setValue(image, forKey: sizeKey)
            return image
        }

        let images = await loadImages(from: tiles)
        let loadedImages = images.compactMap(\.self)
        let isComplete = loadedImages.count == images.count
        AppLog.info(self, "playlist cover cache render key=\(cacheKey) loaded=\(loadedImages.count)/\(images.count)")
        guard !loadedImages.isEmpty else {
            AppLog.warning(self, "playlist cover cache render produced no source images key=\(cacheKey)")
            return latestImages.value(forKey: sizeKey)
        }

        let image = Self.render(images: loadedImages, sideLength: sideLength, scale: scale)
        memoryCache.setValue(Cover(image: image, isComplete: isComplete, renderedAt: .now), forKey: cacheKey)
        latestImages.setValue(image, forKey: sizeKey)
        if isComplete {
            removeFiles { $0.hasPrefix(sizeKey) && $0 != cacheKey }
            write(image: image, to: fileURL)
        }
        return image
    }

    func cachedOrRenderedImage(
        for playlist: Playlist,
        sideLength: CGFloat,
        scale: CGFloat,
        shuffled: Bool = false,
        paths: LibraryPaths?,
        apiBaseURL: URL?,
    ) async -> UIImage? {
        await image(for: playlist, sideLength: sideLength, scale: scale, shuffled: shuffled) { entry, width, height in
            paths?.cachedArtworkURL(for: entry.trackID)
                ?? APIClient.resolveMediaURL(entry.artworkURL, width: width, height: height, baseURL: apiBaseURL)
        }
    }
}

extension LibraryPaths {
    nonisolated func cachedArtworkURL(for trackID: String) -> URL? {
        let url = artworkCacheURL(for: trackID)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

private extension PlaylistCoverArtworkCache {
    static func gridDimension(for tileCount: Int) -> Int {
        max(Int(Double(tileCount).squareRoot()), 1)
    }

    /// The tiles of the largest grid the playlist's artwork can fill. Songs
    /// that share a cover count once, and songs without artwork are passed
    /// over, so the grid has no empty cells.
    static func tiles(
        from songs: [PlaylistEntry],
        sidePixels: Int,
        urlResolver: (PlaylistEntry, Int, Int) -> URL?,
    ) -> [Tile] {
        let estimatedDimension = gridDimension(for: min(Set(songs.map(coverIdentity(for:))).count, maximumTileCount))
        let tilePixels = max(sidePixels / estimatedDimension, 1)

        var seenKeys = Set<String>()
        var tiles: [Tile] = []
        for song in songs where tiles.count < maximumTileCount {
            let key = coverIdentity(for: song)
            guard !seenKeys.contains(key), let url = urlResolver(song, tilePixels, tilePixels) else {
                continue
            }
            seenKeys.insert(key)
            tiles.append(Tile(identity: tileIdentity(of: url), url: url))
        }

        let dimension = gridDimension(for: tiles.count)
        return Array(tiles.prefix(dimension * dimension))
    }

    /// Names a file by its track and version, not by its path: the app's
    /// container moves with every update.
    static func tileIdentity(of url: URL) -> String {
        guard url.isFileURL else {
            return url.absoluteString
        }
        return "\(url.lastPathComponent)@\(ArtworkImageSource.fileVersion(of: url) ?? 0)"
    }

    static func fingerprint(of tiles: [Tile]) -> String {
        let identities = tiles.map(\.identity).joined(separator: "\n")
        return SHA256.hash(data: Data(identities.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func coverIdentity(for entry: PlaylistEntry) -> String {
        if let artworkURL = normalizedIdentity(entry.artworkURL) {
            return "artwork:\(artworkURL)"
        }

        if let albumID = normalizedIdentity(entry.albumID), albumID.isKnownAlbumID {
            return "album-id:\(albumID)"
        }

        if let albumTitle = normalizedIdentity(entry.albumTitle), albumTitle != "unknown album" {
            return "album-name:\(albumTitle)"
        }

        return "song:\(entry.trackID)"
    }

    static func normalizedIdentity(_ value: String?) -> String? {
        guard let value else {
            return nil
        }

        let normalized = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return normalized.isEmpty ? nil : normalized
    }

    static func render(images: [UIImage], sideLength: CGFloat, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale

        let size = CGSize(width: sideLength, height: sideLength)
        let gridDimension = gridDimension(for: images.count)
        let cellLength = sideLength / CGFloat(gridDimension)

        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            for index in 0 ..< (gridDimension * gridDimension) {
                let row = index / gridDimension
                let column = index % gridDimension
                let rect = CGRect(
                    x: CGFloat(column) * cellLength,
                    y: CGFloat(row) * cellLength,
                    width: cellLength,
                    height: cellLength,
                )
                drawAspectFill(images[index], in: rect)
            }
        }
    }

    static func drawAspectFill(_ image: UIImage, in rect: CGRect) {
        guard image.size.width > 0, image.size.height > 0 else {
            return
        }

        let scale = max(rect.width / image.size.width, rect.height / image.size.height)
        let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let drawRect = CGRect(
            x: rect.midX - drawSize.width / 2,
            y: rect.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height,
        )

        guard let context = UIGraphicsGetCurrentContext() else {
            image.draw(in: rect)
            return
        }

        context.saveGState()
        context.clip(to: rect)
        image.draw(in: drawRect)
        context.restoreGState()
    }

    /// Loads the tiles side by side, so one server that does not answer
    /// delays the cover by one timeout and not by one per tile.
    func loadImages(from tiles: [Tile]) async -> [UIImage?] {
        await withTaskGroup(of: (Int, UIImage?).self) { group in
            for (index, tile) in tiles.enumerated() {
                group.addTask {
                    await (index, Self.retrieveImage(from: tile.url))
                }
            }
            var images = [UIImage?](repeating: nil, count: tiles.count)
            for await (index, image) in group {
                images[index] = image
            }
            return images
        }
    }

    static func retrieveImage(from url: URL) async -> UIImage? {
        await withCheckedContinuation { continuation in
            KingfisherManager.shared.retrieveImage(
                with: ArtworkImageSource.source(for: url),
                options: ArtworkImageSource.options(for: url),
            ) { result in
                switch result {
                case let .success(value):
                    continuation.resume(returning: value.image)
                case .failure:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func cachedImage(forKey cacheKey: String, fileURL: URL) -> UIImage? {
        if let cover = memoryCache.value(forKey: cacheKey) {
            if cover.isComplete || cover.renderedAt.duration(to: .now) < incompleteCoverLifetime {
                AppLog.verbose(self, "playlist cover cache memory hit key=\(cacheKey)")
                return cover.image
            }
            return nil
        }
        guard let image = UIImage(contentsOfFile: fileURL.path) else {
            return nil
        }
        memoryCache.setValue(Cover(image: image, isComplete: true, renderedAt: .now), forKey: cacheKey)
        AppLog.verbose(self, "playlist cover cache disk hit key=\(cacheKey)")
        return image
    }

    static func sidePixels(_ sideLength: CGFloat, _ scale: CGFloat) -> Int {
        max(Int((sideLength * scale).rounded()), 1)
    }

    static func playlistKey(for playlist: Playlist) -> String {
        "\(keyVersion)-\(playlist.id.uuidString)-"
    }

    static func sizeKey(for playlist: Playlist, sidePixels: Int) -> String {
        "\(playlistKey(for: playlist))\(sidePixels)-"
    }

    /// Earlier versions stored covers they had rendered before the songs'
    /// artwork was there, as blank squares. None of their files are reused.
    func removeOutdatedFilesIfNeeded() {
        guard !hasRemovedOutdatedFiles else { return }
        hasRemovedOutdatedFiles = true
        removeFiles { !$0.hasPrefix("\(Self.keyVersion)-") }
    }

    func removeFiles(where shouldRemove: (String) -> Bool) {
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for file in files where shouldRemove(file.deletingPathExtension().lastPathComponent) {
            try? fileManager.removeItem(at: file)
        }
    }

    func write(image: UIImage, to fileURL: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try image.pngData()?.write(to: fileURL, options: .atomic)
        } catch {
            AppLog.error(self, "write playlist cover cache failed url=\(fileURL.path) error=\(error.localizedDescription)")
        }
    }
}
