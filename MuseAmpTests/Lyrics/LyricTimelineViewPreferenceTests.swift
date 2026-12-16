import ConfigurableKit
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import MuseAmpPlayerKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct LyricTimelineViewPreferenceTests {
    /// Lyrics are converted when they load, so a load after the switch shows
    /// that the new setting applies. Lyrics edited in between stand in for
    /// the conversion itself, which depends on the device language.
    @Test
    func `changing the Chinese conversion setting loads the visible lyrics again`() async throws {
        let key = AppPreferences.lyricsAutoConvertChineseKey
        let previousValue = AppPreferences.isLyricsAutoConvertChineseEnabled
        defer { ConfigurableKit.set(value: previousValue, forKey: key) }
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let track = PlaybackTrack(id: "lyrics-setting", title: "Song", artistName: "Artist")
        environment.playbackController.snapshot = PlaybackSnapshot(
            state: .paused,
            queue: [track],
            playerIndex: 0,
            currentTime: 0,
            duration: 180,
            repeatMode: .off,
            shuffled: false,
            source: .library,
            isCurrentTrackLiked: false,
            outputDevice: nil,
        )
        try environment.lyricsCacheStore.saveLyrics("Before", for: track.id)
        let view = LyricTimelineView(environment: environment)
        try await waitUntil(lines(in: view) == ["Before"])

        try environment.lyricsCacheStore.saveLyrics("After", for: track.id)
        ConfigurableKit.set(value: !previousValue, forKey: key)

        try await waitUntil(lines(in: view) == ["After"])
    }

    private func lines(in view: LyricTimelineView) -> [String] {
        view.items.compactMap { item in
            guard case let .staticLine(_, text) = item else { return nil }
            return text
        }
    }
}
