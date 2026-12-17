//
//  Extension+UIAlertController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

extension UIAlertController {
    /// Adds an action whose handler runs once the alert has gone away, so the
    /// handler can present the next controller from the same presenter.
    /// The preferred action is the one the alert emphasizes and the one
    /// Return triggers.
    @discardableResult
    func addAction(
        title: String,
        style: UIAlertAction.Style = .default,
        isPreferred: Bool = false,
        handler: @escaping @MainActor () -> Void = {},
    ) -> UIAlertAction {
        let action = UIAlertAction(title: title, style: style) { [weak self] _ in
            guard let self else {
                handler()
                return
            }
            performAfterDismissal(handler)
        }
        addAction(action)
        if isPreferred {
            preferredAction = action
        }
        return action
    }

    /// UIKit calls an action's handler once the alert is dismissed. Should
    /// the alert still be on its way out, `body` waits for that to finish.
    func performAfterDismissal(_ body: @escaping @MainActor () -> Void) {
        guard isBeingDismissed, let coordinator = transitionCoordinator else {
            body()
            return
        }
        coordinator.animate(alongsideTransition: nil) { _ in
            body()
        }
    }
}
