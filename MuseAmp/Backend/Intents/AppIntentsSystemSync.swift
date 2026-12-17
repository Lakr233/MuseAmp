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
/// the ones Spotlight lists. `AppIntentsRefreshSchedule` decides when:
/// bursts are coalesced and plays, which only change the suggestions, are
/// throttled and never touch Spotlight.
@available(iOS 17.0, *)
@MainActor
final class AppIntentsSystemSync {
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []
    private var schedule: AppIntentsRefreshSchedule
    private var pendingRefresh: Task<Void, Never>?
    /// The library changed since Spotlight last took a refresh. Cleared
    /// only once one succeeds, so a failed one is sent again by the next
    /// refresh, whatever starts it.
    private(set) var spotlightIsStale = false
    /// Counts library changes; a Spotlight refresh that began before the
    /// latest one leaves `spotlightIsStale` set for the refresh it scheduled.
    private var libraryChangeCount = 0
    /// The running Spotlight refresh; the next one waits for it.
    private var spotlightRefresh: Task<Void, Never>?
    private let now: () -> ContinuousClock.Instant
    private let sleep: @Sendable (ContinuousClock.Instant) async throws -> Void
    private let updateParameters: @MainActor () -> Void
    /// Nil before iOS 18, which has no entity index.
    private let refreshSpotlight: (@MainActor () async throws -> Void)?

    /// The app's sync: the system's App Shortcuts and Spotlight, following
    /// the library, playlist and play history notifications.
    convenience init() {
        var refreshSpotlight: (@MainActor () async throws -> Void)?
        if #available(iOS 18.0, *) {
            let index = SpotlightEntityIndex(
                store: CoreSpotlightEntityStore(),
                stateStore: SpotlightIndexedStateFile(url: SpotlightIndexedStateFile.defaultURL),
            )
            refreshSpotlight = {
                try await index.refresh(using: IntentLibraryLookup.load())
            }
        }
        self.init(
            updateParameters: { MuseAmpShortcuts.updateAppShortcutParameters() },
            refreshSpotlight: refreshSpotlight,
        )
        observeNotifications()
    }

    init(
        timing: AppIntentsRefreshSchedule.Timing = .init(),
        now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleep: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) },
        updateParameters: @escaping @MainActor () -> Void,
        refreshSpotlight: (@MainActor () async throws -> Void)?,
    ) {
        schedule = AppIntentsRefreshSchedule(timing: timing)
        self.now = now
        self.sleep = sleep
        self.updateParameters = updateParameters
        self.refreshSpotlight = refreshSpotlight
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func observeNotifications() {
        let changes: [(Notification.Name, AppIntentsRefreshSchedule.Change)] = [
            (.playlistsDidChange, .library),
            (.libraryDidSync, .library),
            (.playHistoryDidChange, .playHistory),
        ]
        observers = changes.map { name, change in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.record(change)
                }
            }
        }
    }

    /// Refreshes once the library is open, so a launch publishes what
    /// changed while the app was not running.
    func start(environmentLoader: AppEnvironmentLoader) {
        Task { @MainActor [weak self] in
            do {
                _ = try await environmentLoader.load()
            } catch {
                AppLog.error("AppIntentsSystemSync", "start environment failed error=\(error.localizedDescription)")
                return
            }
            self?.record(.library)
        }
    }

    func record(_ change: AppIntentsRefreshSchedule.Change) {
        if change == .library {
            spotlightIsStale = true
            libraryChangeCount += 1
        }
        let previousDue = schedule.dueAt
        schedule.record(change, at: now())
        guard let due = schedule.dueAt, due != previousDue || pendingRefresh == nil else {
            return
        }
        pendingRefresh?.cancel()
        let sleep = sleep
        pendingRefresh = Task { @MainActor [weak self] in
            do {
                try await sleep(due)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            pendingRefresh = nil
            refresh()
        }
    }

    /// Waits for the scheduled refresh and the Spotlight refresh it starts.
    func settle() async {
        if let pending = pendingRefresh {
            await pending.value
        }
        if let spotlight = spotlightRefresh {
            await spotlight.value
        }
    }

    private func refresh() {
        schedule.didRefresh(at: now())
        AppLog.info("AppIntentsSystemSync", "refresh app shortcut parameters spotlightIsStale=\(spotlightIsStale)")
        updateParameters()
        guard spotlightIsStale, let refreshSpotlight else { return }
        let changeCount = libraryChangeCount
        let previous = spotlightRefresh
        spotlightRefresh = Task { @MainActor [weak self] in
            await previous?.value
            do {
                try await refreshSpotlight()
                guard let self, libraryChangeCount == changeCount else { return }
                spotlightIsStale = false
            } catch {
                AppLog.error("AppIntentsSystemSync", "spotlight refresh failed, kept stale error=\(error.localizedDescription)")
            }
        }
    }
}
