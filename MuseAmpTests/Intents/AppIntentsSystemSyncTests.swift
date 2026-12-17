//
//  AppIntentsSystemSyncTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import Testing

/// When the App Shortcut parameters and Spotlight are refreshed (review
/// M2): bursts are one refresh, downloads at most one a minute, plays at
/// most one every ten minutes.
struct AppIntentsRefreshScheduleTests {
    private let start = ContinuousClock.now

    private func at(_ seconds: Double) -> ContinuousClock.Instant {
        start + .milliseconds(Int(seconds * 1000))
    }

    /// Runs the changes in time order and returns when refreshes ran, in
    /// seconds; each refresh runs at its due time.
    private func refreshTimes(_ changes: [(Double, AppIntentsRefreshSchedule.Change)]) -> [Double] {
        var schedule = AppIntentsRefreshSchedule()
        var times: [Double] = []
        func runDue(before instant: ContinuousClock.Instant?) {
            guard let due = schedule.dueAt, instant.map({ due <= $0 }) ?? true else {
                return
            }
            schedule.didRefresh(at: due)
            times.append(Double((due - start).components.seconds) + Double((due - start).components.attoseconds) / 1e18)
        }
        for (seconds, change) in changes {
            runDue(before: at(seconds))
            schedule.record(change, at: at(seconds))
        }
        runDue(before: nil)
        return times.map { ($0 * 1000).rounded() / 1000 }
    }

    @Test
    func `library changes close together are one refresh`() {
        #expect(refreshTimes([(0, .library), (1, .library), (1.5, .library)]) == [3.5])
    }

    @Test
    func `a download posting a change per song refreshes at most once a minute`() {
        // One song every 5 seconds for three minutes: 36 changes.
        let songs = stride(from: 5.0, through: 180, by: 5).map { ($0, AppIntentsRefreshSchedule.Change.library) }

        let times = refreshTimes([(0, .library)] + songs)

        #expect(times == [2, 62, 122, 182])
    }

    @Test
    func `a stream without a pause still refreshes every five minutes`() {
        let stream = stride(from: 100.0, through: 500, by: 1).map { ($0, AppIntentsRefreshSchedule.Change.library) }

        #expect(refreshTimes([(0, .library)] + stream) == [2, 400, 502])
    }

    @Test
    func `plays refresh the suggestions at most every ten minutes`() {
        let plays: [(Double, AppIntentsRefreshSchedule.Change)] = [
            (10, .playHistory), (200, .playHistory), (400, .playHistory), (650, .playHistory),
        ]

        #expect(refreshTimes([(0, .library)] + plays) == [2, 602, 1202])
    }

    @Test
    func `a library change brings a waiting play refresh forward`() {
        var schedule = AppIntentsRefreshSchedule()
        schedule.record(.library, at: at(0))
        schedule.didRefresh(at: at(2))
        schedule.record(.playHistory, at: at(30))
        #expect(schedule.dueAt == at(602))

        schedule.record(.library, at: at(40))
        #expect(schedule.dueAt == at(62))
        // A play while it waits changes nothing.
        schedule.record(.playHistory, at: at(41))
        #expect(schedule.dueAt == at(62))
    }
}

/// What a refresh does: the parameters every time, Spotlight only after a
/// library change and until it succeeds (review L6).
@MainActor
struct AppIntentsSystemSyncTests {
    @MainActor
    private final class Calls {
        var parameters = 0
        var spotlight = 0
        var spotlightFails = false
    }

    private struct Refused: Error {}

    @available(iOS 17.0, *)
    private func makeSync(_ calls: Calls) -> AppIntentsSystemSync {
        AppIntentsSystemSync(
            // Due refreshes run at once; the schedule's times are tested above.
            sleep: { _ in },
            updateParameters: { calls.parameters += 1 },
            refreshSpotlight: {
                calls.spotlight += 1
                if calls.spotlightFails {
                    throw Refused()
                }
            },
        )
    }

    @Test
    @available(iOS 17.0, *)
    func `plays refresh the suggestions but never Spotlight`() async {
        let calls = Calls()
        let sync = makeSync(calls)

        sync.record(.library)
        await sync.settle()
        #expect(calls.parameters == 1)
        #expect(calls.spotlight == 1)
        #expect(!sync.spotlightIsStale)

        sync.record(.playHistory)
        await sync.settle()
        #expect(calls.parameters == 2)
        #expect(calls.spotlight == 1)
    }

    @Test
    @available(iOS 17.0, *)
    func `a failed Spotlight refresh stays stale and is sent again`() async {
        let calls = Calls()
        let sync = makeSync(calls)
        calls.spotlightFails = true

        sync.record(.library)
        await sync.settle()
        #expect(calls.spotlight == 1)
        #expect(sync.spotlightIsStale)

        // The next refresh, even one for a play, sends Spotlight again.
        calls.spotlightFails = false
        sync.record(.playHistory)
        await sync.settle()
        #expect(calls.spotlight == 2)
        #expect(!sync.spotlightIsStale)
    }
}
