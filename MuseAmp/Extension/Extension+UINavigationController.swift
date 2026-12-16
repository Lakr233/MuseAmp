//
//  Extension+UINavigationController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

extension UINavigationController {
    /// What tapping the tab or sidebar item that is already selected does:
    /// back to the root list, then up to its top.
    func popToRootAndScrollToTop(animated: Bool) {
        // Off screen there is nothing to see, and an animated pop would wait
        // for a window.
        let animated = animated && viewIfLoaded?.window != nil
        let root = viewControllers.first ?? self
        let scrollToTop = { [weak root] in
            root?.scrollPrimaryScrollViewToTop(animated: animated)
        }

        guard viewControllers.count > 1 else {
            scrollToTop()
            return
        }

        popToRootViewController(animated: animated)
        if animated, let coordinator = transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in scrollToTop() }
        } else {
            scrollToTop()
        }
    }
}
