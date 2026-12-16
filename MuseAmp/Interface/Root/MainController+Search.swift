//
//  MainController+Search.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import LNPopupController
import Then
import UIKit

extension MainController {
    func makeSearchKeyCommand() -> UIKeyCommand {
        UIKeyCommand(
            title: String(localized: "Search"),
            action: #selector(openSearchFromKeyboard),
            input: "f",
            modifierFlags: .command,
        ).then {
            // Command-F is also the system's Find command.
            $0.wantsPriorityOverSystemBehavior = true
        }
    }

    /// Shows Search in whichever layout is on screen and focuses its field.
    /// Does nothing under a sheet, where the log viewer has its own search.
    @objc func openSearchFromKeyboard() {
        guard presentedViewController == nil else { return }
        let navigationController: UINavigationController?
        if currentLayoutMode == .compact {
            let tabBarController = compactTabBarController
            if tabBarController.popupPresentationState == .open {
                tabBarController.closePopup(animated: true)
            }
            tabBarController.selectRootDestination(.search)
            navigationController = tabBarController.selectedViewController as? UINavigationController
        } else {
            selectDestination(.search)
            syncSidebarSelection()
            navigationController = activeContentNavigationController
        }
        (navigationController?.viewControllers.first as? SearchViewController)?.focusSearchField()
    }

    /// Whether the sidebar's Search row was tapped while Search is on screen
    /// already, which works like tapping the Search tab again.
    func handleSearchReselection(_ destination: RootDestination) -> Bool {
        guard destination == .search, selectedDestination == .search, selectedPlaylistID == nil,
              popupContainerController.popupPresentationState != .open,
              let searchViewController = activeContentNavigationController?.viewControllers.first as? SearchViewController,
              searchViewController.viewIfLoaded != nil
        else { return false }
        searchViewController.handleReselection(animated: true)
        return true
    }
}
