//
//  AppIntentsSystemSync.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents
import Foundation

/// Keeps what the system knows about Muse Amp's library current: the
/// playlists, albums and artists Siri phrases expand over. Changes arrive
/// in bursts (an import, a sync), so they are coalesced.
@available(iOS 17.0, *)
@MainActor
final class AppIntentsSystemSync {
    static let coalescingDelay: Duration = .seconds(2)

    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []
    private var pendingRefresh: Task<Void, Never>?

    init() {
        let names: [Notification.Name] = [.playlistsDidChange, .libraryDidSync, .playHistoryDidChange]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleRefresh()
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
            self?.scheduleRefresh()
        }
    }

    private func scheduleRefresh() {
        pendingRefresh?.cancel()
        pendingRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.coalescingDelay)
            guard !Task.isCancelled, let self else { return }
            pendingRefresh = nil
            refresh()
        }
    }

    private func refresh() {
        AppLog.info("AppIntentsSystemSync", "refresh app shortcut parameters")
        MuseAmpShortcuts.updateAppShortcutParameters()
    }
}
