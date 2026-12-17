//
//  IntentRouteTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import LNPopupController
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

/// Screens App Intents and Spotlight results open: they wait for the
/// window while the app launches, then open in whichever layout is shown.
@MainActor
@Suite(.serialized)
struct IntentRouteTests {
    private final class Receiver: IntentRouteReceiver {
        var routes: [IntentRoute] = []

        func open(_ route: IntentRoute) {
            routes.append(route)
        }
    }

    @Test
    func `the last route waits for the window and opens once`() {
        let routes = IntentRoutes()
        routes.open(.nowPlaying)
        routes.open(.search("rain"))
        #expect(routes.pendingRoute == .search("rain"))

        let receiver = Receiver()
        routes.attach(receiver)
        #expect(receiver.routes == [.search("rain")])
        #expect(routes.pendingRoute == nil)

        routes.open(.nowPlaying)
        #expect(receiver.routes == [.search("rain"), .nowPlaying])
        #expect(routes.pendingRoute == nil)
    }

    @Test
    func `a route waits again once the window is gone`() {
        let routes = IntentRoutes()
        do {
            let receiver = Receiver()
            routes.attach(receiver)
        }
        let playlistID = UUID()

        routes.open(.playlist(playlistID))

        #expect(routes.pendingRoute == .playlist(playlistID))
    }

    @Test
    func `search runs the text and keeps it in history in both layouts`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let session = environment.searchSession
        let root = MainController(environment: environment)
        let first = "intentroute\(Int.random(in: 1000 ... 9999))"
        let second = "\(first)b"
        try await withWindow(showing: root, size: CGSize(width: 1024, height: 768)) { _ in
            root.transitionToMode(.compact)
            root.open(.search(first))
            #expect(root.compactTabBarController.selectedRootDestination == .search)
            #expect(session.state.text == first)
            #expect(session.state.history.contains(first))

            root.transitionToMode(.relaxed)
            root.selectDestination(.albums)
            root.open(.search(second))
            #expect(root.selectedDestination == .search)
            #expect(session.state.text == second)
            #expect(session.state.history.contains(second))
            let screen = try #require(
                root.activeContentNavigationController?.viewControllers.first as? SearchViewController,
            )
            await waitUntil("the screen shows the searched text") { screen.presented.query?.text == second }
        }
        session.removeHistory(first)
        session.removeHistory(second)
        session.clear()
    }

    @Test
    func `a playlist opens its page in both layouts`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let playlist = environment.playlistStore.createPlaylist(name: "Road")
        let root = MainController(environment: environment)
        try await withWindow(showing: root, size: CGSize(width: 1024, height: 768)) { _ in
            root.transitionToMode(.relaxed)
            root.open(.playlist(playlist.id))
            #expect(root.selectedPlaylistID == playlist.id)

            root.transitionToMode(.compact)
            root.compactTabBarController.selectRootDestination(.albums)
            root.open(.playlist(playlist.id))
            #expect(root.compactTabBarController.selectedRootDestination == .playlistList)
            let navigationController = try #require(
                root.compactTabBarController.selectedViewController as? UINavigationController,
            )
            let page = try #require(navigationController.topViewController as? PlaylistDetailViewController)
            #expect(page.playlistID == playlist.id)
        }
    }

    @Test
    func `an album and an artist open on the shown page`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let root = MainController(environment: environment)
        try await withWindow(showing: root, size: CGSize(width: 1024, height: 768)) { _ in
            root.transitionToMode(.relaxed)
            root.selectDestination(.albums)

            root.open(.album(id: "album-1", title: "Coast", artistName: "Beta"))
            let navigationController = try #require(root.activeContentNavigationController)
            let album = try #require(navigationController.topViewController as? AlbumDetailViewController)
            #expect(album.shows(AlbumReference(albumID: "album-1")))

            // The album's push animates; a push during it waits for its end.
            root.open(.artist(key: "beta", name: "Beta"))
            await waitUntil("the artist page is on top") {
                (navigationController.topViewController as? ArtistDetailViewController)?.reference.key == "beta"
            }
        }
    }

    @Test
    func `Now Playing stays closed with nothing queued`() async throws {
        let sandbox = TestLibrarySandbox()
        let root = MainController(environment: sandbox.makeEnvironment())
        try await withWindow(showing: root, size: CGSize(width: 1024, height: 768)) { _ in
            root.transitionToMode(.compact)
            root.open(.nowPlaying)
            #expect(root.compactTabBarController.popupPresentationState != .open)

            root.transitionToMode(.relaxed)
            root.open(.nowPlaying)
            #expect(!root.isNowPlayingPopupOpen)
        }
    }
}
