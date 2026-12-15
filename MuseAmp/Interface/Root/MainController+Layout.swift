//
//  MainController+Layout.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import SnapKit
import UIKit

// MARK: - Layout Installation

extension MainController {
    // MARK: - Compact Layout

    func installCompactLayout() {
        guard compactTabBarController.parent == nil else { return }

        AppLog.info("MainController+Layout", "installCompactLayout")
        embedChild(compactTabBarController, in: self)
    }

    /// Detaches the tab shell but keeps it, so its tabs and navigation stacks
    /// survive a size-class round trip. Detaching releases its Now Playing;
    /// the next install rebuilds it.
    func teardownCompactLayout() {
        guard let compactTabBarController = compactTabBarControllerIfLoaded,
              compactTabBarController.parent != nil
        else { return }
        AppLog.info("MainController+Layout", "teardownCompactLayout")
        detachChild(compactTabBarController)
    }

    // MARK: - Relaxed Layout (UISplitViewController)

    func installRelaxedLayout() {
        guard rootSplitViewController.parent == nil else { return }

        AppLog.info("MainController+Layout", "installRelaxedLayout selectedPlaylistID=\(selectedPlaylistID?.uuidString ?? "nil")")
        // The split view keeps its view, and the column layout of its last
        // size, while the compact layout is installed. A display mode change
        // lays the columns out at once; inside the rotation or fold that
        // brought the size class back, UIKit then raises "unexpected column
        // dimension for resizing". Only the first install sets it directly.
        if rootSplitViewController.isViewLoaded {
            restoreRelaxedDisplayModeAfterTransition()
        } else {
            rootSplitViewController.preferredDisplayMode = .oneBesideSecondary
        }
        // Constant after the first install; skipping unchanged values keeps
        // a reinstall from scheduling a column layout mid-transition.
        if rootSplitViewController.preferredSplitBehavior != .tile {
            rootSplitViewController.preferredSplitBehavior = .tile
        }
        if rootSplitViewController.primaryBackgroundStyle != .sidebar {
            rootSplitViewController.primaryBackgroundStyle = .sidebar
        }
        if rootSplitViewController.preferredPrimaryColumnWidthFraction != 0.22 {
            rootSplitViewController.preferredPrimaryColumnWidthFraction = 0.22
        }
        if rootSplitViewController.minimumPrimaryColumnWidth != 180 {
            rootSplitViewController.minimumPrimaryColumnWidth = 180
        }
        if rootSplitViewController.maximumPrimaryColumnWidth != 320 {
            rootSplitViewController.maximumPrimaryColumnWidth = 320
        }
        rootSplitViewController.presentsWithGesture = true
        rootSplitViewController.delegate = self

        rootSplitViewController.setViewController(sidebarViewController, for: .primary)

        let nav: UINavigationController = if let selectedPlaylistID {
            playlistNavigationController(for: selectedPlaylistID)
        } else {
            contentNavigationController(for: selectedDestination)
        }
        installContentNavigationController(nav)
        contentContainerController.view.tintColor = .accent
        rootSplitViewController.setViewController(contentContainerController, for: .secondary)

        embedChild(rootSplitViewController, in: self)
    }

    /// Sets the sidebar back beside the content once the size transition
    /// that reinstalled the split view has finished, unless the layout has
    /// changed again by then.
    private func restoreRelaxedDisplayModeAfterTransition() {
        let generation = layoutTransitionGeneration
        let restore: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self,
                  layoutTransitionGeneration == generation,
                  rootSplitViewController.parent === self,
                  rootSplitViewController.preferredDisplayMode != .oneBesideSecondary
            else { return }
            AppLog.info("MainController+Layout", "restoreRelaxedDisplayModeAfterTransition")
            rootSplitViewController.preferredDisplayMode = .oneBesideSecondary
        }
        let queued = transitionCoordinator?.animate(
            alongsideTransition: nil,
            completion: { _ in restore() },
        ) ?? false
        guard !queued else { return }
        DispatchQueue.main.async(execute: restore)
    }

    func installCatalystLayout() {
        installRelaxedLayout()
        AppLog.info("MainController+Layout", "installCatalystLayout applying Catalyst overrides")
        rootSplitViewController.presentsWithGesture = false

        // Hide the sidebar toggle button so the sidebar stays always visible.
        rootSplitViewController.navigationItem.leftBarButtonItem = nil
        sidebarViewController.navigationItem.leftBarButtonItem = nil
        rootSplitViewController.displayModeButtonVisibility = .never

        #if targetEnvironment(macCatalyst)
            updateDetailColumnTitlebarInset()
        #endif
    }

    #if targetEnvironment(macCatalyst)
        /// The hidden title bar still reserves its height as a top safe-area
        /// inset. While the sidebar is shown it sits under the traffic
        /// lights, so the detail column gives the inset back and its
        /// navigation bar sits in the traffic-light row instead of under an
        /// empty band. With the sidebar hidden (View > Hide Sidebar) the
        /// detail column keeps the inset, so its back button clears the
        /// traffic lights.
        func updateDetailColumnTitlebarInset(sidebarVisible: Bool? = nil) {
            guard currentLayoutMode == .catalyst else { return }
            let sidebarVisible = sidebarVisible ?? rootSplitViewController.isSidebarVisible
            let titlebarHeight = sidebarVisible ? view.safeAreaInsets.top : 0
            let insets = UIEdgeInsets(top: -titlebarHeight, left: 0, bottom: 0, right: 0)
            guard contentContainerController.additionalSafeAreaInsets != insets else { return }
            contentContainerController.additionalSafeAreaInsets = insets
            relayoutDetailNavigationControllers()
        }

        /// When the inset shrinks and no size changes, UINavigationController
        /// moves its bar up in the next layout pass but leaves its top view
        /// controller's safe area at the old, taller value, so the content
        /// sits a titlebar height below the bar. A second pass, with the bar
        /// already in place, corrects it.
        private func relayoutDetailNavigationControllers() {
            contentContainerController.view.layoutIfNeeded()
            for child in contentContainerController.children {
                child.view.setNeedsLayout()
                child.view.layoutIfNeeded()
            }
        }

    #endif

    func teardownRelaxedLayout() {
        AppLog.info("MainController+Layout", "teardownRelaxedLayout")
        unbindPlaybackPopup()

        if let activeNav = activeContentNavigationController {
            detachChild(activeNav)
        }
        detachChild(rootSplitViewController)
    }

    // MARK: - Content Installation

    func installContentNavigationController(_ nav: UINavigationController) {
        if let current = contentContainerController.children.first, current !== nav {
            detachChild(current)
        }

        guard nav.parent == nil else { return }
        embedChild(nav, in: contentContainerController)
    }

    func embedChild(_ child: UIViewController, in parent: UIViewController) {
        parent.addChild(child)
        parent.view.addSubview(child.view)
        child.view.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        child.didMove(toParent: parent)
    }

    func detachChild(_ child: UIViewController) {
        guard child.parent != nil else { return }
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
    }
}

// MARK: - UISplitViewControllerDelegate

extension MainController: UISplitViewControllerDelegate {
    func splitViewController(
        _: UISplitViewController,
        topColumnForCollapsingToProposedTopColumn _: UISplitViewController.Column,
    ) -> UISplitViewController.Column {
        .primary
    }

    func splitViewController(
        _: UISplitViewController,
        willShow column: UISplitViewController.Column,
    ) {
        guard column == .primary else { return }
        handleSidebarVisibilityChange(willBeVisible: true)
    }

    func splitViewController(
        _: UISplitViewController,
        willHide column: UISplitViewController.Column,
    ) {
        guard column == .primary else { return }
        handleSidebarVisibilityChange(willBeVisible: false)
    }

    private func handleSidebarVisibilityChange(willBeVisible: Bool) {
        rootSplitViewController.animatePopupBarToCurrentLayout(sidebarWillBeVisible: willBeVisible)
        #if targetEnvironment(macCatalyst)
            animateDetailColumnWithSidebar(sidebarVisible: willBeVisible)
            sidebarToggleWillChange(sidebarVisible: willBeVisible)
        #endif
    }
}
