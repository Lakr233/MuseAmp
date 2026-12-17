//
//  AppIntentsRefreshSchedule.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

/// When the system hears about changes. A refresh republishes the App
/// Shortcut parameters, after which the system asks every entity query for
/// its suggestions, and after a library change it compares Spotlight with
/// the library; both read whole lists, so refreshes are kept rare:
/// - changes close together (an import, a sync) are one refresh, a quiet
///   period after the last of them;
/// - library refreshes are at least a minute apart, so a download, which
///   posts one change per song, refreshes once a minute at most, and once
///   more after its last song;
/// - a stream of changes without a quiet period still refreshes every five
///   minutes;
/// - plays only reorder the suggestions: they refresh at most every ten
///   minutes, and never Spotlight.
nonisolated struct AppIntentsRefreshSchedule: Sendable {
    typealias Instant = ContinuousClock.Instant

    nonisolated enum Change: Sendable {
        /// Playlists or library rows: the suggestions and Spotlight.
        case library
        /// A song was played: only the order of the suggestions.
        case playHistory
    }

    nonisolated struct Timing: Sendable {
        /// Changes closer together than this are one refresh.
        var quietPeriod: Duration = .seconds(2)
        /// The shortest time between a refresh and one for a library change.
        var libraryInterval: Duration = .seconds(60)
        /// The longest a library change waits for a quiet period.
        var longestWait: Duration = .seconds(300)
        /// The shortest time between a refresh and one for a play.
        var playHistoryInterval: Duration = .seconds(600)

        init() {}
    }

    let timing: Timing
    /// When the pending refresh runs; nil when none is pending.
    private(set) var dueAt: Instant?
    /// The first library change the pending refresh covers.
    private var firstChangeAt: Instant?
    private var lastRefreshAt: Instant?

    init(timing: Timing = Timing()) {
        self.timing = timing
    }

    mutating func record(_ change: Change, at now: Instant) {
        switch change {
        case .library:
            let first = firstChangeAt ?? now
            firstChangeAt = first
            var due = now + timing.quietPeriod
            if let lastRefreshAt {
                due = max(due, lastRefreshAt + timing.libraryInterval)
            }
            dueAt = min(due, first + timing.longestWait)
        case .playHistory:
            // A pending refresh republishes the suggestions anyway.
            guard dueAt == nil else {
                return
            }
            var due = now + timing.quietPeriod
            if let lastRefreshAt {
                due = max(due, lastRefreshAt + timing.playHistoryInterval)
            }
            dueAt = due
        }
    }

    /// The pending refresh ran; it covered every change recorded so far.
    mutating func didRefresh(at now: Instant) {
        dueAt = nil
        firstChangeAt = nil
        lastRefreshAt = now
    }
}
