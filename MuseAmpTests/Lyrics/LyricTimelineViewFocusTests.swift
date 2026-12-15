import Combine
@testable import MuseAmp
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct LyricTimelineViewFocusTests {
    @Test
    func `the active line settles at its anchor once the rows above it are measured`() async throws {
        let sandbox = TestLibrarySandbox()
        let view = LyricTimelineView(environment: sandbox.makeEnvironment())
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        view.layoutIfNeeded()
        // Let the binding's initial snapshot (no track playing) land first.
        var initialAttempts = 0
        while !view.items.contains(where: {
            if case .message = $0 {
                return true
            }
            return false
        }), initialAttempts < 80 {
            initialAttempts += 1
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(view.items.contains(where: {
            if case .message = $0 {
                return true
            }
            return false
        }))

        let wrappingText = String(repeating: "a lyric line long enough to wrap ", count: 6)
        let activeLine = 12
        var items: [LyricTimelineView.Item] = [.spacer(LyricTimelineView.Layout.topContentInset)]
        for index in 0 ..< 24 {
            items.append(.line(index, "\(index) \(wrappingText)", index == activeLine))
        }
        items.append(.spacer(LyricTimelineView.Layout.bottomContentInset))
        view.applySnapshot(LyricTimelineView.Snapshot(items: items))
        view.focusCurrentLine()

        let activeRow = IndexPath(row: activeLine + 1, section: 0)
        let tableView = view.tableView
        let anchorY = tableView.bounds.height * LyricTimelineView.Layout.activeLineAnchorFraction
        func distanceFromAnchor() -> CGFloat {
            view.layoutIfNeeded()
            let rowRect = tableView.rectForRow(at: activeRow)
            return abs(rowRect.midY - tableView.contentOffset.y - anchorY)
        }

        var attempts = 0
        while distanceFromAnchor() > 6, attempts < 40 {
            attempts += 1
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(300))

        #expect(tableView.rectForRow(at: activeRow).height > tableView.estimatedRowHeight * 2)
        #expect(distanceFromAnchor() <= 6)
    }

    @Test
    func `stale track lyrics are ignored when playback time resets after a track change`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let view = LyricTimelineView(environment: environment)
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        view.layoutIfNeeded()

        var attempts = 0
        while !view.items.contains(where: {
            if case .message = $0 {
                return true
            }
            return false
        }), attempts < 80 {
            attempts += 1
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(view.items.contains(where: {
            if case .message = $0 {
                return true
            }
            return false
        }))

        let staleLyrics = LyricTimelineView.parseLyrics(from: "[00:00.00]Line 1\n[00:10.00]Line 2")
        view.lyricsPhaseSubject.send(("track-stale", .loaded(staleLyrics)))
        environment.playbackController.playbackTimeSubject.send((0, 60))
        try await Task.sleep(for: .milliseconds(150))

        #expect(!view.items.contains(where: {
            if case .line = $0 {
                return true
            }
            return false
        }))
    }
}
