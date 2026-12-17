//
//  PlaybackControlIntents.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents

/// Plays or pauses, like the play button in Now Playing.
@available(iOS 17.0, *)
nonisolated struct TogglePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Plays or pauses the current song.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        let environment = try await AppDelegate.environmentLoader.load()
        environment.playbackController.togglePlayPause()
        return .result()
    }
}
