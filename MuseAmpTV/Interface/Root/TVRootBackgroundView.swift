import ColorfulX
import Kingfisher
import SnapKit
import UIKit

@MainActor
final class TVRootBackgroundView: UIView {
    private let gradientView: AnimatedMulticolorGradientView = {
        let view = AnimatedMulticolorGradientView()
        view.isUserInteractionEnabled = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.speed /= 2
        view.bias /= 2
        view.noise = 0
        view.transitionSpeed *= 2
        view.renderScale = 1
        view.frameLimit = 30
        return view
    }()

    private let dimOverlay: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        return view
    }()

    private var paletteTask: Task<Void, Never>?
    private var lastArtworkKey: String?
    private let colorCache: NSCache<NSString, NSArray> = {
        let cache = NSCache<NSString, NSArray>()
        cache.countLimit = 32
        return cache
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        addSubview(gradientView)
        addSubview(dimOverlay)

        gradientView.snp.makeConstraints { $0.edges.equalToSuperview() }
        dimOverlay.snp.makeConstraints { $0.edges.equalToSuperview() }

        applyIdleColors()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    deinit {
        paletteTask?.cancel()
    }

    func updateForArtwork(url: URL?) {
        let key = url?.absoluteString ?? ""
        guard key != lastArtworkKey else { return }
        lastArtworkKey = key

        paletteTask?.cancel()
        paletteTask = nil

        guard let url else {
            applyIdleColors()
            return
        }

        let cacheKey = key as NSString
        if let cached = colorCache.object(forKey: cacheKey) as? [UIColor] {
            applyColors(cached)
            return
        }

        paletteTask = Task { [weak self] in
            guard let self else { return }
            let image = await Self.retrieveImage(from: url)
            guard !Task.isCancelled else { return }
            guard let image,
                  let colors = await Self.extractColors(from: image),
                  !colors.isEmpty
            else {
                if !Task.isCancelled {
                    applyIdleColors()
                }
                return
            }
            guard !Task.isCancelled else { return }
            colorCache.setObject(colors as NSArray, forKey: cacheKey)
            applyColors(colors)
        }
    }

    private func applyIdleColors() {
        applyColors(ColorfulPreset.winter.colors)
    }

    private func applyColors(_ colors: [UIColor]) {
        gradientView.setColors(colors, animated: true, repeats: true)
    }

    private nonisolated static func retrieveImage(from url: URL) async -> UIImage? {
        if url.isFileURL {
            return UIImage(contentsOfFile: url.path)
        }
        return await withCheckedContinuation { continuation in
            KingfisherManager.shared.retrieveImage(with: url) { result in
                continuation.resume(returning: try? result.get().image)
            }
        }
    }

    private nonisolated static func extractColors(from image: UIImage) async -> [UIColor]? {
        guard let cgImage = image.cgImage else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> [UIColor]? in
            let size = 64
            var pixelData = [UInt8](repeating: 0, count: size * size * 4)
            guard let context = CGContext(
                data: &pixelData,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ) else {
                return nil
            }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

            var buckets: [Int: (r: Int, g: Int, b: Int, count: Int)] = [:]
            for y in stride(from: 0, to: size, by: 4) {
                for x in stride(from: 0, to: size, by: 4) {
                    let offset = (y * size + x) * 4
                    let r = Int(pixelData[offset])
                    let g = Int(pixelData[offset + 1])
                    let b = Int(pixelData[offset + 2])
                    let brightness = r + g + b
                    guard brightness > 60, brightness < 700, max(r, g, b) - min(r, g, b) > 20 else { continue }

                    let key = (r / 32) * 100 + (g / 32) * 10 + (b / 32)
                    let current = buckets[key] ?? (0, 0, 0, 0)
                    buckets[key] = (current.r + r, current.g + g, current.b + b, current.count + 1)
                }
            }

            let colors = buckets.values
                .sorted { $0.count > $1.count }
                .prefix(4)
                .map { bucket in
                    UIColor(
                        red: CGFloat(bucket.r / bucket.count) / 255.0,
                        green: CGFloat(bucket.g / bucket.count) / 255.0,
                        blue: CGFloat(bucket.b / bucket.count) / 255.0,
                        alpha: 1.0,
                    )
                }
            return colors.isEmpty ? nil : colors
        }.value
    }
}
