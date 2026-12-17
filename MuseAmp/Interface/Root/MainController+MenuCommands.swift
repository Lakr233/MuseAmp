//
//  MainController+MenuCommands.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import LNPopupController
import MuseAmpDatabaseKit
import UIKit

// The window's side of the menu bar and keyboard commands: what has focus
// and which page is on screen.

extension MainController {
    func makeMenuCommandCenter() -> MenuCommandCenter {
        let host = MenuHost(environment: environment, viewController: self, place: MenuPlace(.nowPlaying))
        // File › Import Playlist… may be picked on any page, so it shows
        // the playlist once it is in, as a file opened with the app does.
        host.playlistTransfer.onImportCompleted = { [weak self] playlist in
            self?.showPlaylist(playlist.id)
        }
        return MenuCommandCenter(
            host: host,
            context: { [weak self] in
                self?.menuCommandContext ?? MenuCommandContext(isCovered: true)
            },
            selectionPage: { [weak self] in
                self?.menuSelectionPage
            },
        )
    }

    var menuCommandContext: MenuCommandContext {
        let cover = MenuCommands.topPresentedController(in: self)
        return MenuCommandContext(
            isEditingText: MenuCommands.isEditingText(),
            isCovered: cover != nil,
            isCoveredBySystem: cover.map(MenuCommands.isSystemController) ?? false,
        )
    }

    /// The page on top of the stack on screen, when it has a Select mode
    /// and nothing covers it (a sheet, an alert, Now Playing). Search
    /// presents in its own context, so every child is looked at.
    var menuSelectionPage: MenuSelectionCommandTarget? {
        guard MenuCommands.topPresentedController(in: self) == nil else {
            return nil
        }
        let navigationController: UINavigationController?
        switch currentLayoutMode {
        case .compact:
            guard compactTabBarControllerIfLoaded?.popupPresentationState != .open else {
                return nil
            }
            navigationController = compactTabBarControllerIfLoaded?.selectedViewController as? UINavigationController
        case .relaxed, .catalyst:
            guard popupContainerController.popupPresentationState != .open else {
                return nil
            }
            navigationController = activeContentNavigationController
        case nil:
            return nil
        }
        return navigationController?.topViewController as? MenuSelectionCommandTarget
    }
}
