//
//  OpenScreenIntents.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents

// These open the app. iOS 26 asks for `supportedModes`; earlier systems
// read `openAppWhenRun`, deprecated from iOS 26 on.

/// Opens Search with the text searched, as if typed: the results show and
/// the text joins the search history.
@available(iOS 17.0, *)
struct SearchInAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Search in Muse Amp"
    static let description = IntentDescription("Opens Search in Muse Amp and searches for the text.")
    static let openAppWhenRun = true

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes {
        .foreground
    }

    @Parameter(title: "Text", requestValueDialog: "What do you want to search for?")
    var text: String

    static var parameterSummary: some ParameterSummary {
        Summary("Search for \(\.$text)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        AppDelegate.intentRoutes.open(.search(text))
        return .result()
    }
}

/// Opens Now Playing full screen.
@available(iOS 17.0, *)
struct OpenNowPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Now Playing"
    static let description = IntentDescription("Opens the song that is playing in Muse Amp.")
    static let openAppWhenRun = true

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes {
        .foreground
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        // The saved queue is Now Playing after a relaunch too.
        let actions = try await IntentPlaybackActions.load()
        guard actions.currentTrack != nil else {
            throw IntentFailure.nothingPlaying
        }
        AppDelegate.intentRoutes.open(.nowPlaying)
        return .result()
    }
}
