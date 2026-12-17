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
/// Shortcuts app without a phrase. The system allows ten App Shortcuts.
///
/// Spotlight lists one result per library item for each phrase that names
/// an entity (`\(\.$target)`), and a tap runs that phrase's shortcut. So
/// playlists, albums and artists are named only by the Open shortcuts: a
/// tap on one opens its page. The Play and Add to Playlist shortcuts keep
/// their generic phrases, and Siri or Shortcuts asks which item.
@available(iOS 17.0, *)
nonisolated struct MuseAmpShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor {
        .red
    }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenPlaylistIntent(),
            phrases: [
                "Open the playlist \(\.$target) in \(.applicationName)",
                "Open a playlist in \(.applicationName)",
            ],
            shortTitle: "Open Playlist",
            systemImageName: "music.note.list",
        )
        AppShortcut(
            intent: OpenAlbumIntent(),
            phrases: [
                "Open the album \(\.$target) in \(.applicationName)",
                "Open an album in \(.applicationName)",
            ],
            shortTitle: "Open Album",
            systemImageName: "square.stack",
        )
        AppShortcut(
            intent: OpenArtistIntent(),
            phrases: [
                "Open the artist \(\.$target) in \(.applicationName)",
                "Open an artist in \(.applicationName)",
            ],
            shortTitle: "Open Artist",
            systemImageName: "music.mic",
        )
        AppShortcut(
            intent: PlayPlaylistIntent(),
            phrases: [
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
            intent: PlayAlbumIntent(),
            phrases: [
                "Play an album in \(.applicationName)",
            ],
            shortTitle: "Play Album",
            systemImageName: "square.stack",
        )
        AppShortcut(
            intent: PlayArtistIntent(),
            phrases: [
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
            intent: AddCurrentSongToPlaylistIntent(),
            phrases: [
                "Add this song to a playlist in \(.applicationName)",
            ],
            shortTitle: "Add to Playlist",
            systemImageName: "text.badge.plus",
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
