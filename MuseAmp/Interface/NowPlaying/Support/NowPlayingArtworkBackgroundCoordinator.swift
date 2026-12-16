//
//  NowPlayingArtworkBackgroundCoordinator.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import DominantColors
import Foundation
import Kingfisher
import LRUCache
import UIKit

@MainActor
final class NowPlayingArtworkBackgroundCoordinator {
    typealias BackgroundSource = NowPlayingControlIslandViewModel.BackgroundSource

    /// Shared by every Now Playing controller: a fold builds a new one, and
    /// extracting the palette again would leave it untinted meanwhile.
    private static let artworkPaletteCache = LRUCache<String, [UIColor]>(countLimit: 32)

    private let backgroundView: NowPlayingArtworkBackgroundView
    private let logOwner: String
    private let currentArtworkURL: () -> URL?
    private let idleColors: [UIColor]

    private var paletteTask: Task<Void, Never>?
    private(set) var lastBackgroundSource: BackgroundSource = .idle
    /// The artwork whose palette `backgroundView` shows, nil while it is idle.
    private var tintedArtworkURL: URL?

    init(
        backgroundView: NowPlayingArtworkBackgroundView,
        logOwner: String,
        currentArtworkURL: @escaping () -> URL?,
        idleColors: [UIColor] = NowPlayingArtworkBackgroundCoordinator.defaultIdleColors(),
    ) {
        self.backgroundView = backgroundView
        self.logOwner = logOwner
        self.currentArtworkURL = currentArtworkURL
        self.idleColors = idleColors
    }

    deinit {
        paletteTask?.cancel()
    }

    func applyIdleBackground() {
        cancel()
        lastBackgroundSource = .idle
        tintedArtworkURL = nil
        backgroundView.apply(colors: idleColors)
    }

    func cancel() {
        paletteTask?.cancel()
        paletteTask = nil
    }

    func update(using backgroundSource: BackgroundSource) {
        switch (lastBackgroundSource, backgroundSource) {
        case let (.artwork(previousURL), .artwork(currentURL)):
            if previousURL == currentURL, tintedArtworkURL == currentURL {
                return
            }
        case (.idle, .idle):
            return
        default:
            break
        }

        lastBackgroundSource = backgroundSource
        cancel()

        switch backgroundSource {
        case .idle:
            applyIdleBackground()
        case let .artwork(url):
            applyPalette(
                for: url,
                fallbackToIdle: true,
                isStillCurrent: { [weak self] in self?.lastBackgroundSource == backgroundSource },
                extract: { [weak self] in await self?.paletteColors(for: url) },
            )
        }
    }

    func updateFromDisplayedArtwork(url: URL, image: UIImage) {
        guard case let .artwork(currentURL) = lastBackgroundSource,
              currentURL == url
        else {
            return
        }

        applyPalette(
            for: url,
            fallbackToIdle: false,
            isStillCurrent: { [weak self] in self?.currentArtworkURL() == url },
            extract: { [weak self] in await self?.extractPalette(from: image) },
        )
    }

    nonisolated static func defaultIdleColors() -> [UIColor] {
        [
            UIColor(white: 0.45, alpha: 1),
            UIColor(white: 0.50, alpha: 1),
            UIColor(white: 0.52, alpha: 1),
            UIColor(white: 0.48, alpha: 1),
        ]
    }

    private func applyPalette(
        for url: URL,
        fallbackToIdle: Bool,
        isStillCurrent: @escaping () -> Bool,
        extract: @escaping () async -> [UIColor]?,
    ) {
        if let cachedColors = Self.artworkPaletteCache.value(forKey: url.absoluteString) {
            tintedArtworkURL = url
            backgroundView.apply(colors: cachedColors)
            return
        }

        cancel()
        paletteTask = Task { [weak self] in
            let colors = await extract()
            guard let self, !Task.isCancelled, isStillCurrent() else { return }
            if let colors {
                Self.artworkPaletteCache.setValue(colors, forKey: url.absoluteString)
                tintedArtworkURL = url
                backgroundView.apply(colors: colors)
            } else if fallbackToIdle {
                tintedArtworkURL = nil
                backgroundView.apply(colors: idleColors)
            }
        }
    }

    private func paletteColors(for artworkURL: URL) async -> [UIColor]? {
        guard let image = await retrieveArtworkImage(from: artworkURL) else {
            return nil
        }
        return await extractPalette(from: image)
    }

    private func retrieveArtworkImage(from artworkURL: URL) async -> UIImage? {
        if artworkURL.isFileURL {
            let image = UIImage(contentsOfFile: artworkURL.path)
            if image == nil {
                AppLog.warning(
                    logOwner,
                    "artwork background load failed source=file artwork=\(artworkURL.redactedLogDescription)",
                )
            }
            return image
        }

        let artworkDescription = artworkURL.redactedLogDescription
        let logOwner = logOwner
        return await withCheckedContinuation { continuation in
            KingfisherManager.shared.retrieveImage(
                with: ArtworkImageSource.source(for: artworkURL),
                options: ArtworkImageSource.options(for: artworkURL),
            ) { result in
                switch result {
                case let .success(value):
                    continuation.resume(returning: value.image)
                case let .failure(error):
                    AppLog.warning(
                        logOwner,
                        "artwork background load failed source=remote artwork=\(artworkDescription) error=\(error)",
                    )
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func extractPalette(from image: UIImage) async -> [UIColor]? {
        let imageData = image.pngData() ?? image.jpegData(compressionQuality: 1)
        let logOwner = logOwner
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let imageData,
                      let decodedImage = UIImage(data: imageData)
                else {
                    AppLog.warning(logOwner, "artwork background palette decode failed")
                    continuation.resume(returning: nil)
                    return
                }

                let extracted = (try? DominantColors.dominantColors(
                    uiImage: decodedImage,
                    quality: .best,
                    maxCount: 4,
                    options: [.excludeBlack, .excludeWhite, .excludeGray],
                )) ?? []

                continuation.resume(returning: extracted)
            }
        }
    }
}
