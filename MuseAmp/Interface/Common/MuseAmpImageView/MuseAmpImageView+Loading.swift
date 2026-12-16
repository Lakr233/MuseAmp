import Foundation
import Kingfisher
import UIKit

extension MuseAmpImageView {
    static let diskLoadQueue = DispatchQueue(
        label: "wiki.qaq.MuseAmp.MuseAmpImageView.disk",
        qos: .userInitiated,
        attributes: .concurrent,
    )

    func loadImage(url: URL?) {
        guard let url else {
            invalidateCurrentLoad()
            currentURL = nil
            currentCacheKey = nil
            pendingPreviewImage = nil
            pendingPreviewSourceURL = nil
            showPlaceholderState()
            return
        }

        // Artwork that was replaced keeps its URL but not its cache key.
        let key = ArtworkImageSource.cacheKey(for: url)
        guard url != currentURL || key != currentCacheKey else {
            if let image = imageView.image {
                onImageLoaded(url, image)
            }
            return
        }

        let previousImage = imageView.image
        invalidateCurrentLoad()
        currentURL = url
        currentCacheKey = key
        let ticket = loadID
        let cache = KingfisherManager.shared.cache

        if let cached = cache.retrieveImageInMemoryCache(forKey: key) {
            applyLoadedImage(cached, from: url)
            return
        }

        if previousImage == nil {
            showPlaceholderState()
            startLoadingShimmer()
        }
        loadFromDiskOrNetwork(url: url, key: key, ticket: ticket, cache: cache)
    }

    private func loadFromDiskOrNetwork(
        url: URL,
        key: String,
        ticket: UInt,
        cache: ImageCache,
    ) {
        Self.diskLoadQueue.async { [weak self] in
            guard let self else { return }
            guard cache.imageCachedType(forKey: key) == .disk else {
                runIfCurrent(ticket: ticket) { $0.startNetworkLoad(url: url, ticket: ticket) }
                return
            }
            decodeDiskImage(url: url, key: key, ticket: ticket, cache: cache)
        }
    }

    private nonisolated func decodeDiskImage(
        url: URL,
        key: String,
        ticket: UInt,
        cache: ImageCache,
    ) {
        let redacted = url.redactedLogDescription
        cache.retrieveImageInDiskCache(forKey: key) { [weak self] result in
            switch result {
            case let .success(image):
                guard let image else {
                    self?.runIfCurrent(ticket: ticket) { $0.startNetworkLoad(url: url, ticket: ticket) }
                    return
                }

                image.prepareForDisplay { [weak self] decoded in
                    let finalImage = decoded ?? image
                    cache.store(finalImage, forKey: key, toDisk: false)
                    self?.runIfCurrent(ticket: ticket) { $0.applyLoadedImage(finalImage, from: url) }
                }
            case let .failure(error):
                let message = error.localizedDescription
                self?.runIfCurrent(ticket: ticket) { view in
                    AppLog.warning(view, "disk cache retrieval failed url=\(redacted) error=\(message)")
                    view.startNetworkLoad(url: url, ticket: ticket)
                }
            }
        }
    }

    private nonisolated func runIfCurrent(
        ticket: UInt,
        _ action: @escaping @MainActor (MuseAmpImageView) -> Void,
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, loadID == ticket else { return }
            action(self)
        }
    }

    private func startNetworkLoad(url: URL, ticket: UInt) {
        let existingImage = imageView.image
        imageView.kf.setImage(
            with: ArtworkImageSource.source(for: url),
            placeholder: existingImage,
            options: ArtworkImageSource.options(for: url) + [.transition(.none)],
        ) { [weak self] result in
            guard let self, loadID == ticket else { return }
            switch result {
            case let .success(value):
                applyLoadedImage(value.image, from: url)
            case let .failure(error):
                AppLog.error(self, "loadImage failure url=\(url.redactedLogDescription) error=\(error.localizedDescription)")
                if existingImage != nil {
                    showImageState()
                } else {
                    showPlaceholderState()
                }
            }
        }
    }

    func applyLoadedImage(_ image: UIImage, from url: URL) {
        imageView.image = image
        pendingPreviewImage = image
        pendingPreviewSourceURL = url
        onImageLoaded(url, image)
        showImageState()
    }
}

nonisolated extension URL {
    var redactedLogDescription: String {
        if isFileURL {
            return "file:\(lastPathComponent)"
        }
        let host = host ?? "remote"
        let pathComponent = lastPathComponent.isEmpty ? "/" : lastPathComponent
        return "\(host)/\(pathComponent)"
    }
}
