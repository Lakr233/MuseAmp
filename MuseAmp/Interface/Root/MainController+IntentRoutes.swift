//
//  MainController+IntentRoutes.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import LNPopupController
import UIKit

/// Screens App Intents and Spotlight results open, in whichever layout is
/// on screen.
extension MainController: IntentRouteReceiver {
    func open(_ route: IntentRoute) {
        // A sheet would cover the screen the route opens.
        if let presentedViewController, !presentedViewController.isBeingDismissed {
            dismiss(animated: true) { [weak self] in
                self?.show(route)
            }
            return
        }
        show(route)
    }

    private func show(_ route: IntentRoute) {
        switch route {
        case let .search(text):
            showSearch(for: text)
        case .nowPlaying:
            openNowPlaying()
        case let .playlist(playlistID):
            closingNowPlaying { [weak self] in
                self?.showPlaylist(playlistID)
            }
        case let .album(albumID, title, artistName):
            openFromNowPlaying(.album(AlbumReference(albumID: albumID, title: title, artistName: artistName)))
        case let .artist(key, name):
            openFromNowPlaying(.artist(ArtistReference(key: key, name: name, serverID: nil)))
        }
    }

    /// Search with the text searched, as if typed and submitted: the
    /// results show and the text joins the search history. Without text
    /// the field is focused, as Command-F does.
    private func showSearch(for text: String) {
        guard let searchViewController = revealSearch() else {
            AppLog.warning("MainController+IntentRoutes", "showSearch found no Search screen")
            return
        }
        guard !text.isEmpty else {
            searchViewController.focusSearchField()
            return
        }
        searchViewController.navigationController?.popToRootViewController(animated: false)
        searchViewController.loadViewIfNeeded()
        searchViewController.runHistoryEntry(text)
    }

    private func closingNowPlaying(then action: @escaping () -> Void) {
        let container: UIViewController? = currentLayoutMode == .compact
            ? compactTabBarControllerIfLoaded
            : popupContainerController
        guard let container, container.popupPresentationState == .open else {
            action()
            return
        }
        container.closePopup(animated: true, completion: action)
    }
}
