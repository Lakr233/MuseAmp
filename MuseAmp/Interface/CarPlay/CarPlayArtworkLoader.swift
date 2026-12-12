//
//  CarPlayArtworkLoader.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

#if canImport(CarPlay) && !targetEnvironment(macCatalyst)
    import CarPlay
    import ImageIO
    import Kingfisher
    import LRUCache
    import MuseAmpDatabaseKit
    import UIKit

    /// Loads row artwork for the CarPlay lists, sized for the car's display.
    /// Library artwork comes from the on-device artwork cache, playlist
    /// covers from the same cover cache the iPhone list uses.
    @MainActor
    final class CarPlayArtworkLoader {
        private let paths: LibraryPaths
        private let playlistStore: PlaylistStore
        private let playlistCoverArtworkCache: PlaylistCoverArtworkCache
        private let apiBaseURL: URL?
        private let cache = LRUCache<String, UIImage>(countLimit: 400)

        init(environment: AppEnvironment) {
            paths = environment.paths
            playlistStore = environment.playlistStore
            playlistCoverArtworkCache = environment.playlistCoverArtworkCache
            apiBaseURL = environment.apiClient.baseURL
        }

        /// The car display's traits, used to draw placeholders and symbols.
        var carTraitCollection = UITraitCollection(displayScale: 2) {
            didSet {
                placeholders.removeAll()
            }
        }

        private var displayScale: CGFloat {
            max(carTraitCollection.displayScale, 1)
        }

        private var placeholders: [String: UIImage] = [:]

        /// A square tile with a note symbol, as the iPhone shows for songs
        /// without artwork. Neutral greys keep it readable in light and dark.
        func placeholder(for artwork: CarPlayArtwork) -> UIImage? {
            let key: String
            switch artwork {
            case .none:
                return nil
            case .track, .url:
                key = "tile|music.note"
            case .playlist:
                key = "tile|music.note.list"
            case let .symbol(name):
                key = "symbol|\(name)"
            }
            if let image = placeholders[key] {
                return image
            }
            let image = switch artwork {
            case let .symbol(name):
                Self.makeSymbolImage(symbolName: name, carTraitCollection: carTraitCollection)
            case .playlist:
                Self.makePlaceholder(symbolName: "music.note.list", scale: displayScale)
            default:
                Self.makePlaceholder(symbolName: "music.note", scale: displayScale)
            }
            placeholders[key] = image
            return image
        }

        private static func makePlaceholder(symbolName: String, scale: CGFloat) -> UIImage {
            let size = CPListItem.maximumImageSize
            return UIGraphicsImageRenderer(size: size, format: rendererFormat(scale: scale)).image { context in
                UIColor(white: 0.55, alpha: 0.3).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                drawSymbol(symbolName, color: UIColor(white: 0.6, alpha: 1), pointSize: size.height * 0.42, in: size)
            }
        }

        /// An action symbol centred in a list image square, in the label
        /// colour of the car's light and dark appearances.
        private static func makeSymbolImage(symbolName: String, carTraitCollection: UITraitCollection) -> UIImage {
            let size = CPListItem.maximumImageSize
            let scale = max(carTraitCollection.displayScale, 1)
            let asset = UIImageAsset()
            for style in [UIUserInterfaceStyle.light, .dark] {
                let traits = UITraitCollection(traitsFrom: [
                    UITraitCollection(userInterfaceStyle: style),
                    UITraitCollection(displayScale: scale),
                ])
                let color = UIColor.label.resolvedColor(with: traits)
                let image = UIGraphicsImageRenderer(size: size, format: rendererFormat(scale: scale)).image { _ in
                    drawSymbol(symbolName, color: color, pointSize: size.height * 0.45, in: size)
                }
                asset.register(image, with: traits)
            }
            return asset.image(with: carTraitCollection)
        }

        private static func rendererFormat(scale: CGFloat) -> UIGraphicsImageRendererFormat {
            let format = UIGraphicsImageRendererFormat()
            format.scale = max(scale, 1)
            format.opaque = false
            return format
        }

        private static func drawSymbol(_ name: String, color: UIColor, pointSize: CGFloat, in size: CGSize) {
            let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            guard let symbol = UIImage(systemName: name, withConfiguration: configuration)?
                .withTintColor(color, renderingMode: .alwaysOriginal)
            else {
                return
            }
            let origin = CGPoint(
                x: (size.width - symbol.size.width) / 2,
                y: (size.height - symbol.size.height) / 2,
            )
            symbol.draw(in: CGRect(origin: origin, size: symbol.size))
        }

        func cachedImage(for artwork: CarPlayArtwork) -> UIImage? {
            guard let key = cacheKey(for: artwork) else { return nil }
            return cache.value(forKey: key)
        }

        func invalidate(trackIDs: [String]) {
            for trackID in trackIDs {
                cache.removeValue(forKey: "track|\(trackID)")
            }
        }

        func image(for artwork: CarPlayArtwork, pixelSize: CGFloat) async -> UIImage? {
            guard let key = cacheKey(for: artwork) else { return nil }
            if let cached = cache.value(forKey: key) {
                return cached
            }
            let image: UIImage? = switch artwork {
            case .none, .symbol:
                nil
            case let .track(trackID):
                await Self.downscaledImage(at: paths.artworkCacheURL(for: trackID), pixelSize: pixelSize)
            case let .url(url):
                await remoteOrFileImage(url: url, pixelSize: pixelSize)
            case let .playlist(id):
                await playlistImage(id: id, pixelSize: pixelSize)
            }
            if let image {
                cache.setValue(image, forKey: key)
            }
            return image
        }

        private func cacheKey(for artwork: CarPlayArtwork) -> String? {
            switch artwork {
            case .none, .symbol:
                return nil
            case let .track(trackID):
                return "track|\(trackID)"
            case let .url(url):
                return "url|\(url.absoluteString)"
            case let .playlist(id):
                guard let playlist = playlistStore.playlist(for: id) else { return nil }
                let timestamp = Int((playlist.updatedAt.timeIntervalSince1970 * 1000).rounded())
                return "playlist|\(id.uuidString)|\(timestamp)|\(playlist.songs.count)"
            }
        }

        private func remoteOrFileImage(url: URL, pixelSize: CGFloat) async -> UIImage? {
            if url.isFileURL {
                return await Self.downscaledImage(at: url, pixelSize: pixelSize)
            }
            do {
                let result = try await KingfisherManager.shared.retrieveImage(
                    with: url,
                    options: [.processor(DownsamplingImageProcessor(size: CGSize(width: pixelSize, height: pixelSize)))],
                )
                return result.image
            } catch {
                AppLog.warning(self, "remote artwork load failed error=\(error.localizedDescription)")
                return nil
            }
        }

        private func playlistImage(id: UUID, pixelSize: CGFloat) async -> UIImage? {
            guard let playlist = playlistStore.playlist(for: id) else { return nil }
            if let coverData = playlist.coverImageData {
                return await Self.downscaledImage(data: coverData, pixelSize: pixelSize)
            }
            guard !playlist.songs.isEmpty else { return nil }
            let paths = paths
            let apiBaseURL = apiBaseURL
            return await playlistCoverArtworkCache.image(
                for: playlist,
                sideLength: pixelSize,
                scale: 1,
            ) { entry, width, height in
                let localURL = paths.artworkCacheURL(for: entry.trackID)
                if FileManager.default.fileExists(atPath: localURL.path) {
                    return localURL
                }
                return APIClient.resolveMediaURL(entry.artworkURL, width: width, height: height, baseURL: apiBaseURL)
            }
        }

        private nonisolated static func downscaledImage(at url: URL, pixelSize: CGFloat) async -> UIImage? {
            await Task.detached(priority: .utility) {
                guard FileManager.default.fileExists(atPath: url.path),
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil)
                else {
                    return nil
                }
                return thumbnail(from: source, pixelSize: pixelSize)
            }.value
        }

        private nonisolated static func downscaledImage(data: Data, pixelSize: CGFloat) async -> UIImage? {
            await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                    return nil
                }
                return thumbnail(from: source, pixelSize: pixelSize)
            }.value
        }

        private nonisolated static func thumbnail(from source: CGImageSource, pixelSize: CGFloat) -> UIImage? {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(Int(pixelSize.rounded()), 1),
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: image)
        }
    }
#endif
