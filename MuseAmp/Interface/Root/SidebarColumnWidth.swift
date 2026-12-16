//
//  SidebarColumnWidth.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

/// How wide the sidebar may be. The accessibility text sizes need a wider
/// one: at the regular width their words break in the middle.
nonisolated struct SidebarColumnWidth: Equatable {
    let fraction: CGFloat
    let minimum: CGFloat
    let maximum: CGFloat

    init(contentSizeCategory: UIContentSizeCategory) {
        if contentSizeCategory.isAccessibilityCategory {
            fraction = 0.36
            minimum = 280
            maximum = 440
        } else {
            fraction = 0.22
            minimum = 180
            maximum = 320
        }
    }

    /// Skips values that are set already: each one schedules a column layout.
    @MainActor
    func apply(to splitViewController: UISplitViewController) {
        if splitViewController.preferredPrimaryColumnWidthFraction != fraction {
            splitViewController.preferredPrimaryColumnWidthFraction = fraction
        }
        if splitViewController.minimumPrimaryColumnWidth != minimum {
            splitViewController.minimumPrimaryColumnWidth = minimum
        }
        if splitViewController.maximumPrimaryColumnWidth != maximum {
            splitViewController.maximumPrimaryColumnWidth = maximum
        }
    }
}

extension MainController {
    func applySidebarColumnWidth() {
        SidebarColumnWidth(contentSizeCategory: traitCollection.preferredContentSizeCategory)
            .apply(to: rootSplitViewController)
    }

    /// Follows a text size change while the sidebar is on screen. During a
    /// size transition the width waits for its end, like the display mode.
    func contentSizeCategoryDidChange() {
        guard currentLayoutMode != .compact,
              rootSplitViewController.parent === self,
              transitionCoordinator == nil
        else { return }
        applySidebarColumnWidth()
    }
}
