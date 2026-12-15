import UIKit

@MainActor
final class EdgeFadeBlurView: UIVisualEffectView {
    nonisolated enum Direction {
        case blurredTopClearBottom
        case blurredBottomClearTop
    }

    private nonisolated enum Appearance {
        static let maxBlurRadius: CGFloat = 2
        static let maskSideLength: CGFloat = 100
    }

    private let direction: Direction

    init(direction: Direction) {
        self.direction = direction
        super.init(effect: UIBlurEffect(style: .dark))
        isUserInteractionEnabled = false
        alpha = 1
        applyVariableBlurIfAvailable()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window, let backdropLayer = subviews.first?.layer else { return }
        backdropLayer.setValue(window.traitCollection.displayScale, forKey: "scale")
    }

    override func traitCollectionDidChange(_: UITraitCollection?) {
        // The vendored VariableBlur implementation intentionally skips the
        // superclass implementation because it can crash while reconfiguring
        // the private backdrop filter on appearance changes.
    }

    private func applyVariableBlurIfAvailable() {
        defer { hideTintSubviews() }
        let className = String("retliFAC".reversed())
        let selectorName = String(":epyThtiWretlif".reversed())
        guard let filterClass = NSClassFromString(className) as? NSObject.Type,
              let variableBlur = filterClass
              .perform(NSSelectorFromString(selectorName), with: "variableBlur")?
              .takeUnretainedValue() as? NSObject
        else {
            return
        }

        variableBlur.setValue(Appearance.maxBlurRadius, forKey: "inputRadius")
        variableBlur.setValue(makeGradientImage(), forKey: "inputMaskImage")
        variableBlur.setValue(true, forKey: "inputNormalizeEdges")
        subviews.first?.layer.filters = [variableBlur]
    }

    private func hideTintSubviews() {
        for subview in subviews.dropFirst() {
            subview.alpha = 0
        }
    }

    private func makeGradientImage() -> CGImage? {
        let gradientLayer = CAGradientLayer()
        gradientLayer.frame = CGRect(
            x: 0,
            y: 0,
            width: Appearance.maskSideLength,
            height: Appearance.maskSideLength,
        )
        gradientLayer.colors = switch direction {
        case .blurredTopClearBottom:
            [UIColor.black.cgColor, UIColor.clear.cgColor]
        case .blurredBottomClearTop:
            [UIColor.clear.cgColor, UIColor.black.cgColor]
        }
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        gradientLayer.locations = [0, 1]

        let renderer = UIGraphicsImageRenderer(size: gradientLayer.bounds.size)
        return renderer.image { context in
            gradientLayer.render(in: context.cgContext)
        }.cgImage
    }
}
