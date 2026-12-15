import UIKit

@MainActor
class AnimatedTextLabel: UILabel {
    private static let textChangeAnimationDuration: TimeInterval = 0.18

    var disablesAnimations = false {
        didSet {
            if disablesAnimations {
                layer.removeAllAnimations()
            }
        }
    }

    override var text: String? {
        didSet {
            animateTextTransition(previousValue: oldValue, currentValue: text)
        }
    }

    override var attributedText: NSAttributedString? {
        didSet {
            animateTextTransition(previousValue: oldValue?.string, currentValue: attributedText?.string)
        }
    }

    private func animateTextTransition(previousValue: String?, currentValue: String?) {
        guard previousValue != currentValue, !disablesAnimations, window != nil else {
            return
        }

        Interface.transition(
            with: self,
            duration: Self.textChangeAnimationDuration,
            options: [.transitionCrossDissolve, .allowAnimatedContent],
            animations: {},
        )
    }
}
