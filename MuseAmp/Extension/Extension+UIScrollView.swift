//
//  Extension+UIScrollView.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/10/03.
//

import UIKit

extension UIScrollView {
    /// Gives every edge effect that is still shown the soft style. A hidden
    /// edge effect is left alone, so it stays hidden.
    func applySoftEdgeEffects() {
        guard #available(iOS 26.0, tvOS 26.0, *) else { return }
        let edgeEffects = [topEdgeEffect, leftEdgeEffect, bottomEdgeEffect, rightEdgeEffect]
        for edgeEffect in edgeEffects where !edgeEffect.isHidden {
            edgeEffect.style = .soft
        }
    }

    /// Lets the end of the content scroll clear of the bottom edge effect,
    /// which blurs the last row otherwise. Call it from
    /// `viewSafeAreaInsetsDidChange` of the view controller the scroll view
    /// fills. `contentMargin` is the space the content itself ends with.
    func updateSoftEdgeClearance(in viewController: UIViewController, contentMargin: CGFloat = 0) {
        guard #available(iOS 26.0, tvOS 26.0, *) else { return }
        let clearance = max(0, Self.softEdgeClearance(
            safeAreaBottom: viewController.view.safeAreaInsets.bottom,
            isInTabBarController: viewController.tabBarController != nil,
        ) - contentMargin)
        if contentInset.bottom != clearance {
            contentInset.bottom = clearance
        }
    }

    /// The effect reaches some way above the bar at which the safe area ends.
    /// In a tab bar controller it is about 100 points tall even without a bar
    /// at the bottom: the Duo's outer display has its tabs at the side.
    static func softEdgeClearance(safeAreaBottom: CGFloat, isInTabBarController: Bool) -> CGFloat {
        let reachAboveBar: CGFloat = 40
        return isInTabBarController ? max(reachAboveBar, 112 - safeAreaBottom) : reachAboveBar
    }
}
