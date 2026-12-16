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
        navigationController.popToRootAndScrollToTop(animated: animated)
    }
}

extension TabBarController: UITabBarControllerDelegate {
    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        guard tabBarController.selectedViewController === viewController else {
            return true
        }
        handleReselection(of: viewController, animated: true)
        return false
    }
}
