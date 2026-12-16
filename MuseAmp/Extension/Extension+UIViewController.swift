//
//  Extension+UIViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/10/03.
//

import UIKit

extension UIViewController {
    /// True while the controller is being popped, or dismissed together with
    /// the sheet that holds it. Read it in `viewDidDisappear`, which a
    /// cancelled swipe-back or sheet drag never reaches.
    var isLeavingNavigationStack: Bool {
        isMovingFromParent
            || isBeingDismissed
            || navigationController?.isBeingDismissed == true
    }

    /// The controller to present from: this one, or the highest controller
    /// presented above it that is not on its way out. UIKit refuses to
    /// present from a controller that already presents something, and only
    /// logs it, so an alert sent to the root while a sheet is up would never
    /// show.
    var topmostPresenter: UIViewController {
        var presenter = self
        while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
            presenter = presented
        }
        return presenter
    }

    /// Presents from `topmostPresenter`. Use it for a controller handed in
    /// from elsewhere, such as the root, that may already present a sheet.
    func presentOnTop(
        _ viewControllerToPresent: UIViewController,
        animated: Bool,
        completion: (() -> Void)? = nil,
    ) {
        topmostPresenter.present(viewControllerToPresent, animated: animated, completion: completion)
    }
}
