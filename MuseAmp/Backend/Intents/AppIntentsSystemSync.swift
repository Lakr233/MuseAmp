//
//  AppIntentsSystemSync.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents
import Foundation

/// Keeps what the system knows about Muse Amp's library current: the
/// playlists, albums and artists Siri phrases expand over, and from iOS 18
/// the ones Spotlight lists. Changes arrive in bursts (an import, a sync),
/// so they are coalesced. Plays only change the suggestions, never what
/// Spotlight lists.
@available(iOS 17.0, *)
@MainActor
final class AppIntentsSystemSync {
    static let coalescingDelay: Duration = .seconds(2)

    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []
    private var pendingRefresh: Task<Void, Never>?
    private var spotlightIsStale = false
    /// The running Spotlight refresh; the next one waits for it.
    private var spotlightRefresh: Task<Void, Never>?
    /// Nil before iOS 18, which has no entity index.
    private let spotlight: SpotlightEntityIndex?

    init() {
        if #available(iOS 18.0, *) {
            spotlight = SpotlightEntityIndex(
                store: CoreSpotlightEntityStore(),
                stateStore: SpotlightIndexedStateFile(url: SpotlightIndexedStateFile.defaultURL),
            )
        } else {
            spotlight = nil
        }
        let names: [Notification.Name] = [.playlistsDidChange, .libraryDidSync, .playHistoryDidChange]
        observers = names.map { name in
            let changesLibrary = name != .playHistoryDidChange
            return NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleRefresh(libraryChanged: changesLibrary)
                }
            }
        }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Refreshes once the library is open, so a launch publishes playlists
    /// that changed while the app was not running.
    func start(environmentLoader: AppEnvironmentLoader) {
        Task { @MainActor [weak self] in
            do {
                _ = try await environmentLoader.load()
            } catch {
                AppLog.error("AppIntentsSystemSync", "start environment failed error=\(error.localizedDescription)")
                return
            }
            self?.scheduleRefresh(libraryChanged: true)
        }
    }

    private func scheduleRefresh(libraryChanged: Bool) {
        if libraryChanged {
            spotlightIsStale = true
        }
        pendingRefresh?.cancel()
        pendingRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.coalescingDelay)
            guard !Task.isCancelled, let self else { return }
            pendingRefresh = nil
            refresh()
        }
    }

    private func refresh() {
        AppLog.info("AppIntentsSystemSync", "refresh app shortcut parameters spotlightIsStale=\(spotlightIsStale)")
        MuseAmpShortcuts.updateAppShortcutParameters()
        guard spotlightIsStale, let spotlight else { return }
        spotlightIsStale = false
        let previous = spotlightRefresh
        spotlightRefresh = Task { @MainActor in
            await previous?.value
            do {
                try await spotlight.refresh(using: IntentLibraryLookup.load())
            } catch {
                AppLog.error("AppIntentsSystemSync", "spotlight refresh failed error=\(error.localizedDescription)")
            }
        }
    }
}
