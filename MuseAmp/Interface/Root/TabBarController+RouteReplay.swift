//
//  TabBarController+RouteReplay.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

extension TabBarController {
    /// The tab layout's navigation as values: the selected tab, and the
    /// pages and scroll positions of every tab built so far.
    var navigationState: RootNavigationState? {
        guard let selectedSection = selectedRootDestination else { return nil }
        var state = RootNavigationState(selectedSection: selectedSection)
        for (section, navigationController) in tabNavigationControllers {
            state.sections[section] = RouteReplay.capture(navigationController)
        }
        return state
    }

    /// Shows what the sidebar layout showed: rebuilds the pages of every
    /// section it describes, then selects its section. Tabs it does not
    /// describe keep their own pages.
    func applyNavigationState(_ state: RootNavigationState) {
        for (section, sectionState) in state.sections where section != state.selectedSection {
            guard let navigationController = navigationController(
                for: section,
                creating: !sectionState.pages.isEmpty,
            ) else { continue }
            RouteReplay.replay(
                sectionState,
                on: navigationController,
                environment: environment,
                scrollRestoration: .loadedPagesOnly,
            )
        }
        if let navigationController = navigationController(for: state.selectedSection, creating: true) {
            RouteReplay.replay(
                state.selectedState,
                on: navigationController,
                environment: environment,
                scrollRestoration: .allPages,
            )
        }
        selectRootDestination(state.selectedSection)
    }

    /// The navigation controller of a section's tab. Builds the tab's
    /// controllers when `creating` is set and they do not exist yet; nil for
    /// a section without a tab.
    func navigationController(for section: RootDestination, creating: Bool) -> UINavigationController? {
        if let existing = tabNavigationControllers[section] {
            return existing
        }
        guard creating else { return nil }
        if #available(iOS 18.0, *) {
            // Reading the tab's controller runs its provider.
            _ = tab(for: section)?.viewController
        }
        return tabNavigationControllers[section]
    }

    /// Ends Select mode on every tab's root list: the rows it marked are not
    /// carried to the other layout, so a later return would show the mode
    /// with nothing selected.
    func endSelectionOnRootLists() {
        for navigationController in tabNavigationControllers.values {
            guard let root = navigationController.viewControllers.first, root.isEditing else { continue }
            root.setEditing(false, animated: false)
        }
    }
}
