//
//  MuseAmpShortcuts.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents

/// The App Shortcuts Muse Amp offers in Shortcuts, Spotlight and Siri.
/// iOS 17 and later only: iOS 16 runs the app without them.
@available(iOS 17.0, *)
nonisolated struct MuseAmpShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TogglePlaybackIntent(),
            phrases: [
                "Play or pause \(.applicationName)",
            ],
            shortTitle: "Play or Pause",
            systemImageName: "playpause.fill",
        )
    }
}
