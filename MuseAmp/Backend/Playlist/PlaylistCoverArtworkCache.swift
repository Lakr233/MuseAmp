//
//  PlaylistCoverArtworkCache.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Kingfisher
import LRUCache
import MuseAmpDatabaseKit
import UIKit

actor PlaylistCoverArtworkCache {
    private let directory: URL
    private let memoryCache = LRUCache<String, UIImage>(countLimit: 512)

    init(directory: URL? = nil) {
        let cachesDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.directory = directory
            ?? cachesDirectory.appendingPathComponent("PlaylistCoverArtworkCache", isDirectory: true)
    }

    func invalidateCache(for playlist: Playlist) {
        let prefix = cacheKeyPrefix(for: playlist)
        for key in Array(memoryCache.keys) where key.hasPrefix(prefix) {
            memoryCache.removeValue(forKey: key)
        }
        let fileManager = FileManager.default
        if let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in files where file.deletingPathExtension().lastPathComponent.hasPrefix(prefix) {
                try? fileManager.removeItem(at: file)
            }
        }
        AppLog.info(self, "playlist cover cache invalidated playlistID=\(playlist.id)")
    }

    func image(
        for playlist: Playlist,
        sideLength: CGFloat,
        scale: CGFloat,
        shuffled: Bool = false,
        urlResolver: @Sendable @escaping (PlaylistEntry, Int, Int) -> URL?,
    ) async -> UIImage {
        let sidePixels = max(Int((sideLength * scale).rounded()), 1)
        let cacheKey = cacheKey(for: playlist, sidePixels: sidePixels)
        let fileURL = directory.appendingPathComponent(cacheKey).appendingPathExtension("png")

        if !shuffled {
            if let image = memoryCache.value(forKey: cacheKey) {
                AppLog.verbose(self, "playlist cover cache memory hit key=\(cacheKey)")
                return image
            }

            if let image = UIImage(contentsOfFile: fileURL.path) {
                memoryCache.setValue(image, forKey: cacheKey)
                AppLog.verbose(self, "playlist cover cache disk hit key=\(cacheKey)")
                return image
            }
        }

        let songs = shuffled ? playlist.songs.shuffled() : playlist.songs
        let coverSongs = Self.uniqueCoverSongs(from: songs)
        let gridDimension = Self.gridDimension(for: coverSongs.count)
        let tileCount = gridDimension * gridDimension
        AppLog.info(
            self,
            "playlist cover cache render key=\(cacheKey) songs=\(playlist.songs.count) uniqueCovers=\(coverSongs.count) grid=\(gridDimension)x\(gridDimension)",
        )
        let images = await loadImages(
            from: Array(coverSongs.prefix(tileCount)),
            width: sidePixels / gridDimension,
            height: sidePixels / gridDimension,
            urlResolver: urlResolver,
        )
        let successCount = images.count(where: { $0 != nil })
        if successCount == 0 {
            AppLog.warning(
                self,
                "playlist cover cache render produced no source images key=\(cacheKey) requestedTiles=\(tileCount)",
            )
        } else {
            AppLog.verbose(self, "playlist cover cache render loaded images key=\(cacheKey) success=\(successCount)/\(images.count)")
        }
        let image = Self.render(images: images, gridDimension: gridDimension, sideLength: sideLength, scale: scale)
        memoryCache.setValue(image, forKey: cacheKey)
        write(image: image, to: fileURL)
        if !shuffled {
            NotificationCenter.default.post(
                name: .playlistArtworkDidUpdate,
                object: nil,
                userInfo: [AppNotificationUserInfoKey.playlistIDs: [playlist.id]],
            )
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
    ) async -> UIImage {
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
    static func gridDimension(for songCount: Int) -> Int {
        guard songCount > 0 else {
            return 1
        }
        return min(max(Int(floor(sqrt(Double(songCount)))), 1), 8)
    }

    static func uniqueCoverSongs(from songs: [PlaylistEntry]) -> [PlaylistEntry] {
        var seenKeys = Set<String>()
        var coverSongs: [PlaylistEntry] = []

        for song in songs {
            let key = coverIdentity(for: song)
            guard seenKeys.insert(key).inserted else {
                continue
            }
            coverSongs.append(song)
        }

        return coverSongs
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

    static func render(images: [UIImage?], gridDimension: Int, sideLength: CGFloat, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true

        let size = CGSize(width: sideLength, height: sideLength)
        let cellLength = sideLength / CGFloat(gridDimension)
        let placeholderColor = UIColor.systemGray5

        return UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            placeholderColor.setFill()
            rendererContext.cgContext.fill(CGRect(origin: .zero, size: size))

            for index in 0 ..< (gridDimension * gridDimension) {
                let row = index / gridDimension
                let column = index % gridDimension
                let rect = CGRect(
                    x: CGFloat(column) * cellLength,
                    y: CGFloat(row) * cellLength,
                    width: cellLength,
                    height: cellLength,
                )

                if images.indices.contains(index), let image = images[index] {
                    drawAspectFill(image, in: rect)
                }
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

    func loadImages(
        from entries: [PlaylistEntry],
        width: Int,
        height: Int,
        urlResolver: @Sendable @escaping (PlaylistEntry, Int, Int) -> URL?,
    ) async -> [UIImage?] {
        var images: [UIImage?] = []
        for entry in entries {
            guard let url = urlResolver(entry, width, height) else {
                AppLog.verbose(self, "loadImages missing url trackID=\(entry.trackID) rawArtworkURL=\(entry.artworkURL ?? "nil")")
                images.append(nil)
                continue
            }
            await images.append(Self.retrieveImage(from: url))
        }
        return images
    }

    static func retrieveImage(from url: URL) async -> UIImage? {
        await withCheckedContinuation { continuation in
            KingfisherManager.shared.retrieveImage(with: url) { result in
                switch result {
                case let .success(value):
                    continuation.resume(returning: value.image)
                case .failure:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func cacheKeyPrefix(for playlist: Playlist) -> String {
        "v3-\(playlist.id.uuidString)-"
    }

    func cacheKey(for playlist: Playlist, sidePixels: Int) -> String {
        let timestamp = Int((playlist.updatedAt.timeIntervalSince1970 * 1000).rounded())
        return "\(cacheKeyPrefix(for: playlist))\(timestamp)-\(playlist.songs.count)-\(sidePixels)"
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
