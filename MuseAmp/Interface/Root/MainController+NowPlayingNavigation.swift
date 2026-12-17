//
//  MainController+NowPlayingNavigation.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import LNPopupController
import UIKit

extension MainController {
    /// Opens a library page from Now Playing (UI 9): closes the player in
    /// any layout, then pushes once it has closed, so the page is seen
    /// arriving instead of appearing behind the player.
    func openFromNowPlaying(_ destination: LibraryNavigator.Destination) {
        let push = { [weak self] in
            guard let self else { return }
            let navigationController = currentLayoutMode == .compact
                ? compactTabBarController.selectedViewController as? UINavigationController
                : activeContentNavigationController
            guard let navigationController else { return }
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

    /// Opens Now Playing as a tap on the mini player does, in the layout on
    /// screen: the tab bar in the tab layout, the split view in the sidebar
    /// layouts. The playback controller calls it for a tap on the current
    /// song in a list.
    func openNowPlayingAsMiniPlayerTap() {
        let container: UIViewController? = currentLayoutMode == .compact
            ? compactTabBarControllerIfLoaded
            : popupContainerController
        guard let container, container.popupPresentationState == .barPresented else {
            AppLog.info(self, "openNowPlayingAsMiniPlayerTap skipped, no closed mini player")
            return
        }
        container.openPopup(animated: true)
    }
}
