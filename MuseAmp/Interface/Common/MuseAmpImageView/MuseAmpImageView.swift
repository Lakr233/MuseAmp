import Kingfisher
import LRUCache
import SnapKit
import SwifterSwift
import UIKit

@MainActor
class MuseAmpImageView: UIView {
    static let previewFileCache = LRUCache<String, URL>(countLimit: 100)
    private static let shimmerAnimationKey = "amImageView.shimmer"

    let imageView = UIImageView()
    private let placeholderView = UIImageView()
    private lazy var previewPresenter = ImageQuickLookPreviewPresenter(viewController: nil)

    var currentURL: URL?
    var currentCacheKey: String?
    var loadID: UInt = 0
    var pendingPreviewImage: UIImage?
    var pendingPreviewSourceURL: URL?
    private var isShimmerActive = false

    var allowsPreviewOnTap = false {
        didSet {
            tapGestureRecognizer.isEnabled = allowsPreviewOnTap
            imageView.isUserInteractionEnabled = allowsPreviewOnTap
        }
    }

    var onImageLoaded: (URL, UIImage) -> Void = { _, _ in } {
        didSet {
            guard let currentURL, let image = imageView.image else { return }
            onImageLoaded(currentURL, image)
        }
    }

    private var placeholderSymbol = "music.note"
    private let tapGestureRecognizer = UITapGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updatePlaceholderSize()
    }

    func configure(placeholder: String, cornerRadius: CGFloat) {
        placeholderSymbol = placeholder
        layer.cornerRadius = cornerRadius
        imageView.layer.cornerRadius = cornerRadius
        updatePlaceholderSize()
        if imageView.image == nil, currentURL == nil {
            showPlaceholderState()
        }
    }

    func setImage(_ image: UIImage) {
        invalidateCurrentLoad()
        currentURL = nil
        currentCacheKey = nil
        imageView.image = image
        showImageState()
    }

    func reset() {
        invalidateCurrentLoad()
        currentURL = nil
        currentCacheKey = nil
        imageView.image = nil
        pendingPreviewImage = nil
        pendingPreviewSourceURL = nil
        showPlaceholderState()
    }

    func showImageState() {
        stopLoadingShimmer()
        removeNonGeometryAnimations(from: imageView.layer)
        removeNonGeometryAnimations(from: placeholderView.layer)
        imageView.alpha = 1
        placeholderView.alpha = 0
    }

    func showPlaceholderState() {
        stopLoadingShimmer()
        imageView.alpha = 0
        placeholderView.alpha = 1
    }

    func invalidateCurrentLoad() {
        loadID &+= 1
        imageView.kf.cancelDownloadTask()
    }

    func startLoadingShimmer() {
        guard !isShimmerActive else { return }
        isShimmerActive = true
        let animation = CABasicAnimation(keyPath: "backgroundColor")
        animation.fromValue = UIColor.secondarySystemFill.cgColor
        animation.toValue = UIColor.tertiarySystemFill.cgColor
        animation.duration = 0.8
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: Self.shimmerAnimationKey)
    }

    func stopLoadingShimmer() {
        guard isShimmerActive else { return }
        isShimmerActive = false
        layer.removeAnimation(forKey: Self.shimmerAnimationKey)
    }

    @objc func presentPreview() {
        guard allowsPreviewOnTap,
              let viewController = parentViewController,
              let image = pendingPreviewImage,
              let sourceURL = pendingPreviewSourceURL
        else {
            return
        }
        previewPresenter.present(
            image: image,
            sourceURL: sourceURL,
            from: viewController,
            cache: Self.previewFileCache,
        )
    }

    private func setup() {
        backgroundColor = .secondarySystemFill
        clipsToBounds = true

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.alpha = 0

        placeholderView.contentMode = .center
        placeholderView.tintColor = .tertiaryLabel

        addSubview(imageView)
        addSubview(placeholderView)

        imageView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        placeholderView.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.width.height.lessThanOrEqualTo(64)
            make.top.leading.greaterThanOrEqualToSuperview().offset(InterfaceStyle.Spacing.xSmall)
            make.bottom.trailing.lessThanOrEqualToSuperview().offset(-InterfaceStyle.Spacing.xSmall)
        }

        tapGestureRecognizer.addTarget(self, action: #selector(presentPreview))
        tapGestureRecognizer.isEnabled = false
        imageView.isUserInteractionEnabled = false
        imageView.addGestureRecognizer(tapGestureRecognizer)
    }

    /// Cancels in-flight fades but keeps frame animations: removing those
    /// mid layout animation snaps the image to its final frame while this
    /// view's rounded backing still animates, so the two drift apart.
    private func removeNonGeometryAnimations(from layer: CALayer) {
        for key in layer.animationKeys() ?? [] {
            let isGeometry = key.hasPrefix("position")
                || key.hasPrefix("bounds")
                || key.hasPrefix("transform")
                || key.hasPrefix("anchorPoint")
            if !isGeometry {
                layer.removeAnimation(forKey: key)
            }
        }
    }

    private func updatePlaceholderSize() {
        let containerSize = bounds.size.width
        guard containerSize > 0 else { return }
        let symbolSize = min(max(containerSize - 16, 12), 64)
        let configuration = UIImage.SymbolConfiguration(pointSize: symbolSize * 0.45, weight: .light)
        placeholderView.image = UIImage(systemName: placeholderSymbol, withConfiguration: configuration)
    }
}
