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

    /// The scroll view that holds the page's content: the largest visible
    /// one, preferring one that scrolls to top on a status bar tap.
    var primaryScrollView: UIScrollView? {
        guard isViewLoaded else { return nil }
        return Self.primaryScrollView(in: view)
    }

    private static func primaryScrollView(in view: UIView) -> UIScrollView? {
        var best: UIScrollView?
        var bestScore: CGFloat = -.greatestFiniteMagnitude

        func consider(_ scrollView: UIScrollView) {
            guard isEligiblePrimaryScrollView(scrollView) else { return }
            let score = scrollView.bounds.width * scrollView.bounds.height + (scrollView.scrollsToTop ? 1_000_000 : 0)
            if score > bestScore {
                best = scrollView
                bestScore = score
            }
        }

        if let scrollView = view as? UIScrollView {
            consider(scrollView)
        }
        for subview in view.subviews {
            if let found = primaryScrollView(in: subview) {
                consider(found)
            }
        }
        return best
    }

    /// Visible and laid out. Being in a window is not required: a page
    /// beneath another, or in a hidden tab, still has a scroll position.
    private static func isEligiblePrimaryScrollView(_ scrollView: UIScrollView) -> Bool {
        !scrollView.isHidden
            && scrollView.alpha > 0.01
            && scrollView.bounds.width > 0
            && scrollView.bounds.height > 0
    }

    /// Scrolls the page's content back to its top.
    func scrollPrimaryScrollViewToTop(animated: Bool) {
        loadViewIfNeeded()
        guard let scrollView = primaryScrollView else { return }

        let targetOffset = CGPoint(x: scrollView.contentOffset.x, y: -scrollView.adjustedContentInset.top)
        guard abs(scrollView.contentOffset.y - targetOffset.y) > 0.5 else { return }
        scrollView.setContentOffset(targetOffset, animated: animated)
    }
}
