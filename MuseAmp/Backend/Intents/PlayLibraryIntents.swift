//
//  PlayLibraryIntents.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents
import MuseAmpDatabaseKit

/// Plays a playlist from the top, in order or shuffled.
@available(iOS 17.0, *)
struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Playlist"
    static let description = IntentDescription("Plays a playlist, in order or shuffled.")

    @Parameter(title: "Playlist")
    var playlist: PlaylistEntity

    @Parameter(title: "Shuffle", default: false)
    var shuffle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$playlist)") {
            \.$shuffle
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().playPlaylist(id: playlist.id, shuffle: shuffle)
        return .result()
    }
}

@available(iOS 17.0, *)
struct ShuffleLikedSongsIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Shuffle Liked Songs"
    static let description = IntentDescription("Shuffles the songs you like.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().playPlaylist(id: Playlist.likedSongsPlaylistID, shuffle: true)
        return .result()
    }
}

@available(iOS 17.0, *)
struct ShuffleAllSongsIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Shuffle All Songs"
    static let description = IntentDescription("Shuffles every song in your library.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().shuffleLibrary()
        return .result()
    }
}

/// Plays an album in track order, or shuffled.
@available(iOS 17.0, *)
struct PlayAlbumIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Album"
    static let description = IntentDescription("Plays an album from your library.")

    @Parameter(title: "Album")
    var album: AlbumEntity

    @Parameter(title: "Shuffle", default: false)
    var shuffle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$album)") {
            \.$shuffle
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().playAlbum(id: album.id, shuffle: shuffle)
        return .result()
    }
}

/// Plays an artist's songs the way the artist page does.
@available(iOS 17.0, *)
struct PlayArtistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Artist"
    static let description = IntentDescription("Plays the songs of an artist in your library.")

    @Parameter(title: "Artist")
    var artist: ArtistEntity

    @Parameter(title: "Shuffle", default: false)
    var shuffle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$artist)") {
            \.$shuffle
        }
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().playArtist(key: artist.id, name: artist.name, shuffle: shuffle)
        return .result()
    }
}

/// Plays a song, then the rest of its album.
@available(iOS 17.0, *)
struct PlaySongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Song"
    static let description = IntentDescription("Plays a song from your library, then the rest of its album.")

    @Parameter(title: "Song")
    var song: SongEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$song)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        try await IntentPlaybackActions.load().playSong(id: song.id)
        return .result()
    }
}
