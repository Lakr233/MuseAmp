//
//  PlaybackControlIntents.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents

// The intents are plain structs. Conforming to `AppIntent`, which is
// Sendable, already keeps them off the main actor under the default
// isolation, and `nonisolated struct` rejects the storage `@Parameter`
// creates. `perform()` runs on the main actor, where the app's state is.

/// Plays or pauses, like the play button in Now Playing.
@available(iOS 17.0, *)
struct TogglePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Plays or pauses the current song.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().togglePlayPause()
        return .result()
    }
}

/// Resumes the queue where it stopped, also after a relaunch.
@available(iOS 17.0, *)
struct ResumePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Resume"
    static let description = IntentDescription("Resumes the current song.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().resume()
        return .result()
    }
}

@available(iOS 17.0, *)
struct PausePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Pause"
    static let description = IntentDescription("Pauses the current song.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().pause()
        return .result()
    }
}

@available(iOS 17.0, *)
struct NextSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Next Song"
    static let description = IntentDescription("Skips to the next song in the queue.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().next()
        return .result()
    }
}

/// Like the Previous button: back to the start of the song after its first
/// seconds, else to the song before.
@available(iOS 17.0, *)
struct PreviousSongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Previous Song"
    static let description = IntentDescription("Goes back to the start of the song, or to the song before.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().previous()
        return .result()
    }
}
