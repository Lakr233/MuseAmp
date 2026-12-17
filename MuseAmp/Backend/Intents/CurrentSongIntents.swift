//
//  CurrentSongIntents.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents

/// Likes the song that is playing. Running it again never unlikes: it says
/// the song is already liked.
@available(iOS 17.0, *)
struct LikeCurrentSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Like This Song"
    static let description = IntentDescription("Adds the song that is playing to Liked Songs. A song you already like stays liked.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await IntentPlaybackActions.load().likeCurrentSong()
        return .result(dialog: outcome.dialog)
    }
}

/// Adds the song that is playing to a playlist, a second time too, like Add
/// to Playlist in Now Playing.
@available(iOS 17.0, *)
struct AddCurrentSongToPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "Add This Song to a Playlist"
    static let description = IntentDescription("Adds the song that is playing to a playlist.")

    @Parameter(title: "Playlist")
    var playlist: PlaylistEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Add this song to \(\.$playlist)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await IntentPlaybackActions.load().addCurrentSong(toPlaylist: playlist.id)
        switch outcome {
        case let .added(song, playlistName):
            return .result(dialog: "Added “\(song)” to “\(playlistName)”.")
        case let .liked(like):
            return .result(dialog: like.dialog)
        }
    }
}

@available(iOS 17.0, *)
extension IntentPlaybackActions.LikeOutcome {
    var dialog: IntentDialog {
        switch self {
        case let .liked(title):
            "Liked “\(title)”."
        case .alreadyLiked:
            "Already liked."
        }
    }
}
