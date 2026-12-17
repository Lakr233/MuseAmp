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
        revealSearch()?.focusSearchField()
    }

    /// Shows Search in whichever layout is on screen, closing Now Playing.
    @discardableResult
    func revealSearch() -> SearchViewController? {
        let navigationController: UINavigationController?
        if currentLayoutMode == .compact {
            let tabBarController = compactTabBarController
            if tabBarController.popupPresentationState == .open {
                tabBarController.closePopup(animated: true)
            }
            tabBarController.selectRootDestination(.search)
            navigationController = tabBarController.selectedViewController as? UINavigationController
        } else {
            selectDestination(.search, closesNowPlaying: true)
            navigationController = activeContentNavigationController
        }
        return navigationController?.viewControllers.first as? SearchViewController
    }
}
