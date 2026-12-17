//
//  LibraryNavigator.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

/// The one way to open library pages. Every entry (Search, Albums, Songs,
/// playlists, Now Playing, the popup bar, Downloads) passes a reference, so
/// the same album or artist always gives the same page; when that page is
/// already on top it highlights the song (album) or stays (artist) instead
/// of pushing a second copy.
@MainActor
final class LibraryNavigator {
    enum Destination {
        case album(AlbumReference)
        case artist(ArtistReference)
    }

    private let environment: AppEnvironment
    private weak var viewController: UIViewController?

    init(environment: AppEnvironment, viewController: UIViewController?) {
        self.environment = environment
        self.viewController = viewController
    }

    func open(_ destination: Destination, animated: Bool = true) {
        guard let navigationController = viewController?.navigationController
            ?? (viewController as? UINavigationController)
        else {
            AppLog.warning(self, "open skipped: no navigation controller")
            return
        }
        Self.open(destination, in: navigationController, environment: environment, animated: animated)
    }

    /// From Now Playing, which has no stack of its own: the root closes Now
    /// Playing when it is open, then opens the page in the stack on screen.
    func openFromPlayer(_ destination: Destination) {
        let root = viewController?.view.window?.rootViewController
            ?? viewController?.presentingViewController?.view.window?.rootViewController
        guard let main = root as? MainController else {
            AppLog.warning(self, "openFromPlayer skipped: no main controller")
            return
        }
        main.openFromNowPlaying(destination)
    }

    /// The Downloads page, where a song being downloaded shows its progress.
    func openDownloads() {
        guard let navigationController = viewController?.navigationController else {
            AppLog.warning(self, "openDownloads skipped: no navigation controller")
            return
        }
        navigationController.pushViewController(DownloadsViewController(environment: environment), animated: true)
    }

    /// For callers outside a navigation stack of their own (Now Playing,
    /// the popup bar), which find the visible one first.
    static func open(
        _ destination: Destination,
        in navigationController: UINavigationController,
        environment: AppEnvironment,
        animated: Bool = true,
    ) {
        switch destination {
        case let .album(reference):
            guard reference.isOpenable else {
                AppLog.warning("LibraryNavigator", "open album skipped: no album or song ID")
                return
            }
            if let top = navigationController.topViewController as? AlbumDetailViewController, top.shows(reference) {
                top.highlight(songIDs: reference.highlightSongIDs)
                return
            }
            let page = AlbumDetailViewController(reference: reference, environment: environment)
            navigationController.pushViewController(page, animated: animated)
        case let .artist(reference):
            if let top = navigationController.topViewController as? ArtistDetailViewController,
               top.reference.key == reference.key
            {
                return
            }
            let page = ArtistDetailViewController(reference: reference, environment: environment)
            navigationController.pushViewController(page, animated: animated)
        }
    }
}
