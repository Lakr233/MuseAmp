//
//  MainController+NowPlayingNavigation.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import LNPopupController
import UIKit

extension MainController {
    /// The navigation stack library pages open in: the selected tab, or the
    /// sidebar's content.
    var libraryNavigationController: UINavigationController? {
        if currentLayoutMode == .compact {
            return compactTabBarController.selectedViewController as? UINavigationController
        }
        return activeContentNavigationController
    }

    /// Opens a library page from Now Playing (UI 9): closes the player in
    /// any layout, then pushes once it has closed, so the page is seen
    /// arriving instead of appearing behind the player.
    func openFromNowPlaying(_ destination: LibraryNavigator.Destination) {
        let push = { [weak self] in
            guard let self, let navigationController = libraryNavigationController else {
                AppLog.warning("MainController", "openFromNowPlaying skipped: no navigation controller")
                return
            }
            LibraryNavigator.open(destination, in: navigationController, environment: environment)
        }
        let container: UIViewController? = currentLayoutMode == .compact
            ? compactTabBarControllerIfLoaded
            : popupContainerController
        guard let container, container.popupPresentationState == .open else {
            push()
            return
        }
        container.closePopup(animated: true, completion: push)
    }
}
