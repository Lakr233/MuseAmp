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
            viewController.scrollPrimaryScrollViewToTop(animated: animated)
            return
        }
        if let searchViewController = navigationController.viewControllers.first as? SearchViewController {
            searchViewController.handleReselection(animated: animated)
            return
        }
        navigationController.popToRootAndScrollToTop(animated: animated)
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
