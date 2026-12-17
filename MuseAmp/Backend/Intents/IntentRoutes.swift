//
//  IntentRoutes.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

/// A screen an App Intent or a Spotlight result opens.
nonisolated enum IntentRoute: Equatable, Sendable {
    /// Search with this text searched, as if typed.
    case search(String)
    case nowPlaying
    case playlist(UUID)
    case album(id: String, title: String, artistName: String)
    case artist(key: String, name: String)

    /// For the log: which screen, without what was searched.
    var logDescription: String {
        switch self {
        case .search: "search"
        case .nowPlaying: "nowPlaying"
        case let .playlist(id): "playlist id=\(id.uuidString)"
        case let .album(id, _, _): "album id=\(id)"
        case let .artist(key, _): "artist key=\(key)"
        }
    }
}

/// What shows routes: the main window once it has booted.
@MainActor
protocol IntentRouteReceiver: AnyObject {
    func open(_ route: IntentRoute)
}

/// Hands routes to the window. A route can come before the window has
/// booted (Shortcuts or Spotlight launching the app), so the last one
/// waits for it, the way files opened at launch wait for the import.
@MainActor
final class IntentRoutes {
    private weak var receiver: IntentRouteReceiver?
    private(set) var pendingRoute: IntentRoute?

    init() {}

    func open(_ route: IntentRoute) {
        guard let receiver else {
            AppLog.info("IntentRoutes", "open waits for the window route=\(route.logDescription)")
            pendingRoute = route
            return
        }
        AppLog.info("IntentRoutes", "open route=\(route.logDescription)")
        receiver.open(route)
    }

    /// The window shows routes from now on, starting with the waiting one.
    func attach(_ receiver: IntentRouteReceiver) {
        self.receiver = receiver
        guard let route = pendingRoute else { return }
        pendingRoute = nil
        AppLog.info("IntentRoutes", "attach opens the waiting route=\(route.logDescription)")
        receiver.open(route)
    }
}
