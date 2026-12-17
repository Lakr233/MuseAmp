//
//  MuseAmpShortcuts.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents

/// The App Shortcuts Muse Amp offers in Shortcuts, Spotlight and Siri.
/// iOS 17 and later only: iOS 16 runs the app without them. The phrases
/// are translated in AppShortcuts.strings; the other actions are in the
/// Shortcuts app without a phrase.
@available(iOS 17.0, *)
nonisolated struct MuseAmpShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor {
        .red
    }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayPlaylistIntent(),
            phrases: [
                "Play \(\.$playlist) in \(.applicationName)",
                "Play a playlist in \(.applicationName)",
            ],
            shortTitle: "Play Playlist",
            systemImageName: "music.note.list",
        )
        AppShortcut(
            intent: ShuffleLikedSongsIntent(),
            phrases: [
                "Shuffle my liked songs in \(.applicationName)",
                "Shuffle Liked Songs in \(.applicationName)",
            ],
            shortTitle: "Shuffle Liked Songs",
            systemImageName: "heart.fill",
        )
        AppShortcut(
            intent: ShuffleAllSongsIntent(),
            phrases: [
                "Shuffle all songs in \(.applicationName)",
                "Shuffle my library in \(.applicationName)",
            ],
            shortTitle: "Shuffle All Songs",
            systemImageName: "shuffle",
        )
        AppShortcut(
            intent: PlayAlbumIntent(),
            phrases: [
                "Play the album \(\.$album) in \(.applicationName)",
                "Play an album in \(.applicationName)",
            ],
            shortTitle: "Play Album",
            systemImageName: "square.stack",
        )
        AppShortcut(
            intent: PlayArtistIntent(),
            phrases: [
                "Play songs by \(\.$artist) in \(.applicationName)",
                "Play an artist in \(.applicationName)",
            ],
            shortTitle: "Play Artist",
            systemImageName: "music.mic",
        )
        AppShortcut(
            intent: PlaySongIntent(),
            phrases: [
                "Play the song \(\.$song) in \(.applicationName)",
                "Play a song in \(.applicationName)",
            ],
            shortTitle: "Play Song",
            systemImageName: "music.note",
        )
        AppShortcut(
            intent: LikeCurrentSongIntent(),
            phrases: [
                "Like this song in \(.applicationName)",
                "Love this song in \(.applicationName)",
            ],
            shortTitle: "Like This Song",
            systemImageName: "heart",
        )
        AppShortcut(
            intent: AddCurrentSongToPlaylistIntent(),
            phrases: [
                "Add this song to \(\.$playlist) in \(.applicationName)",
                "Add this song to a playlist in \(.applicationName)",
            ],
            shortTitle: "Add to Playlist",
            systemImageName: "text.badge.plus",
        )
        AppShortcut(
            intent: SearchInAppIntent(),
            phrases: [
                "Search in \(.applicationName)",
                "Search \(.applicationName)",
            ],
            shortTitle: "Search",
            systemImageName: "magnifyingglass",
        )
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
