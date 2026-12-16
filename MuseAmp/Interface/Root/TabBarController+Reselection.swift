//
//  TabBarController+Reselection.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import UIKit

extension TabBarController {
    func handleReselection(of viewController: UIViewController, animated: Bool) {
        guard let navigationController = viewController as? UINavigationController else {
            scrollPrimaryScrollViewToTop(in: viewController, animated: animated)
            return
        }

        let root = navigationController.viewControllers.first ?? navigationController
        if let searchViewController = root as? SearchViewController {
            searchViewController.handleReselection(animated: animated)
            return
        }
        let scrollToTop = { [weak self, weak root] in
            guard let self, let root else { return }
            scrollPrimaryScrollViewToTop(in: root, animated: animated)
        }

        guard navigationController.viewControllers.count > 1 else {
            scrollToTop()
            return
        }

        navigationController.popToRootViewController(animated: animated)
        if animated, let coordinator = navigationController.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in scrollToTop() }
        } else {
            scrollToTop()
        }
    }

    private func scrollPrimaryScrollViewToTop(in viewController: UIViewController, animated: Bool) {
        viewController.loadViewIfNeeded()
        guard let scrollView = primaryScrollView(in: viewController.view) else { return }

        let targetOffset = CGPoint(x: scrollView.contentOffset.x, y: -scrollView.adjustedContentInset.top)
        guard abs(scrollView.contentOffset.y - targetOffset.y) > 0.5 else { return }
        scrollView.setContentOffset(targetOffset, animated: animated)
    }

    private func primaryScrollView(in view: UIView) -> UIScrollView? {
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

    private func isEligiblePrimaryScrollView(_ scrollView: UIScrollView) -> Bool {
        (scrollView.window != nil || scrollView.superview != nil)
            && !scrollView.isHidden
            && scrollView.alpha > 0.01
            && scrollView.bounds.width > 0
            && scrollView.bounds.height > 0
    }
}

extension TabBarController: UITabBarControllerDelegate {
    /// The only one of the two that is asked when the tabs are `UITab`s.
    @available(iOS 18.0, *)
    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        guard tabBarController.selectedTab === tab, let viewController = tab.viewController else {
            return true
        }
        handleReselection(of: viewController, animated: true)
        return false
    }

    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        guard tabBarController.selectedViewController === viewController else {
            return true
        }
        handleReselection(of: viewController, animated: true)
        return false
    }
}
