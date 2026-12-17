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
        /// Every size artwork was cached at, so a change can drop them all.
        private var cachedPixelSizes: Set<Int> = []

        /// A square tile with a note symbol, as the iPhone shows for songs
        /// without artwork. Neutral greys keep it readable in light and dark.
        /// `size` is the image size in points, a list row's by default.
        func placeholder(for artwork: CarPlayArtwork, size: CGSize = CPListItem.maximumImageSize) -> UIImage? {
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
            let sizedKey = "\(key)|\(Int(size.width))x\(Int(size.height))"
            if let image = placeholders[sizedKey] {
                return image
            }
            let image = switch artwork {
            case let .symbol(name):
                symbolImage(named: name, size: size)
            case .playlist:
                Self.makePlaceholder(symbolName: "music.note.list", size: size, scale: displayScale)
            default:
                Self.makePlaceholder(symbolName: "music.note", size: size, scale: displayScale)
            }
            placeholders[sizedKey] = image
            return image
        }

        /// An action symbol centred in a square of `size` points, in the
        /// label colour of the car's light and dark appearances.
        func symbolImage(named symbolName: String, size: CGSize, pointSizeRatio: CGFloat = 0.45) -> UIImage {
            Self.makeDynamicImage(size: size, traitCollection: carTraitCollection) { _, traits in
                Self.drawSymbol(
                    symbolName,
                    color: UIColor.label.resolvedColor(with: traits),
                    pointSize: min(size.width, size.height) * pointSizeRatio,
                    in: CGRect(origin: .zero, size: size),
                )
            }
        }

        private static func makePlaceholder(symbolName: String, size: CGSize, scale: CGFloat) -> UIImage {
            UIGraphicsImageRenderer(size: size, format: rendererFormat(scale: scale)).image { context in
                UIColor(white: 0.55, alpha: 0.3).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                drawSymbol(
                    symbolName,
                    color: UIColor(white: 0.6, alpha: 1),
                    pointSize: min(size.width, size.height) * 0.42,
                    in: CGRect(origin: .zero, size: size),
                )
            }
        }

        static func makeDynamicImage(
            size: CGSize,
            traitCollection: UITraitCollection,
            draw: (UIUserInterfaceStyle, UITraitCollection) -> Void,
        ) -> UIImage {
            let scale = max(traitCollection.displayScale, 1)
            let format = rendererFormat(scale: scale)
            let asset = UIImageAsset()
            for style in [UIUserInterfaceStyle.light, .dark] {
                let traits = UITraitCollection(traitsFrom: [
                    UITraitCollection(userInterfaceStyle: style),
                    UITraitCollection(displayScale: scale),
                ])
                let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    draw(style, traits)
                }
                asset.register(image, with: traits)
            }
            return asset.image(with: traitCollection)
        }

        static func rendererFormat(scale: CGFloat) -> UIGraphicsImageRendererFormat {
            let format = UIGraphicsImageRendererFormat()
            format.scale = max(scale, 1)
            format.opaque = false
            return format
        }

        static func drawSymbol(
            _ name: String,
            color: UIColor,
            pointSize: CGFloat,
            weight: UIImage.SymbolWeight = .medium,
            in rect: CGRect,
        ) {
            let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            guard let symbol = UIImage(systemName: name, withConfiguration: configuration)?
                .withTintColor(color, renderingMode: .alwaysOriginal)
            else {
                return
            }
            let origin = CGPoint(
                x: rect.midX - symbol.size.width / 2,
                y: rect.midY - symbol.size.height / 2,
            )
            symbol.draw(in: CGRect(origin: origin, size: symbol.size))
        }

        func cachedImage(for artwork: CarPlayArtwork, pixelSize: CGFloat) -> UIImage? {
            guard let key = cacheKey(for: artwork, pixelSize: pixelSize) else { return nil }
            return cache.value(forKey: key)
        }

        func invalidate(trackIDs: [String]) {
            for trackID in trackIDs {
                for size in cachedPixelSizes {
                    cache.removeValue(forKey: "track|\(trackID)|\(size)")
                }
            }
        }

        func invalidate(playlistIDs: [UUID]) {
            let prefixes = playlistIDs.map { "playlist|\($0.uuidString)|" }
            for key in Array(cache.keys) where prefixes.contains(where: key.hasPrefix) {
                cache.removeValue(forKey: key)
            }
        }

        func image(for artwork: CarPlayArtwork, pixelSize: CGFloat) async -> UIImage? {
            guard let key = cacheKey(for: artwork, pixelSize: pixelSize) else { return nil }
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
                cachedPixelSizes.insert(Self.sizeBucket(pixelSize))
                cache.setValue(image, forKey: key)
            }
            return image
        }

        private nonisolated static func sizeBucket(_ pixelSize: CGFloat) -> Int {
            max(Int(pixelSize.rounded()), 1)
        }

        /// Artwork is cached per size: list rows, tiles and headers each
        /// ask for their own.
        private func cacheKey(for artwork: CarPlayArtwork, pixelSize: CGFloat) -> String? {
            let size = Self.sizeBucket(pixelSize)
            switch artwork {
            case .none, .symbol:
                return nil
            case let .track(trackID):
                return "track|\(trackID)|\(size)"
            case let .url(url):
                return "url|\(url.absoluteString)|\(size)"
            case let .playlist(id):
                guard let playlist = playlistStore.playlist(for: id) else { return nil }
                let timestamp = Int((playlist.updatedAt.timeIntervalSince1970 * 1000).rounded())
                return "playlist|\(id.uuidString)|\(timestamp)|\(playlist.songs.count)|\(size)"
            }
        }

        private func remoteOrFileImage(url: URL, pixelSize: CGFloat) async -> UIImage? {
            if url.isFileURL {
                return await Self.downscaledImage(at: url, pixelSize: pixelSize)
            }
            do {
                let result = try await KingfisherManager.shared.retrieveImage(
                    with: ArtworkImageSource.source(for: url),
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
                return await Self.downscaledImage(pixelSize: pixelSize) {
                    CGImageSourceCreateWithData(coverData as CFData, nil)
                }
            }
            guard !playlist.songs.isEmpty else { return nil }
            let paths = paths
            let apiBaseURL = apiBaseURL
            return await playlistCoverArtworkCache.cachedOrRenderedImage(
                for: playlist,
                sideLength: pixelSize,
                scale: 1,
                paths: paths,
                apiBaseURL: apiBaseURL,
            )
        }

        private nonisolated static func downscaledImage(at url: URL, pixelSize: CGFloat) async -> UIImage? {
            await downscaledImage(pixelSize: pixelSize) {
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return CGImageSourceCreateWithURL(url as CFURL, nil)
            }
        }

        private nonisolated static func downscaledImage(
            pixelSize: CGFloat,
            makeSource: @escaping @Sendable () -> CGImageSource?,
        ) async -> UIImage? {
            await Task.detached(priority: .utility) {
                guard let source = makeSource() else { return nil }
                return thumbnail(from: source, pixelSize: pixelSize)
            }.value
        }

        private nonisolated static func thumbnail(from source: CGImageSource, pixelSize: CGFloat) -> UIImage? {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: sizeBucket(pixelSize),
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: image)
        }
    }
#endif
