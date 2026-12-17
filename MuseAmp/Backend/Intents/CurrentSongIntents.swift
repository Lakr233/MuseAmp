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
/// to Playlist in Now Playing. It asks first, naming the song and the
/// playlist: a Siri phrase or a Spotlight result that names a playlist runs
/// it straight away, and must not add without a yes.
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
        let outcome = try await IntentPlaybackActions.load().addCurrentSong(toPlaylist: playlist.id) { song, playlistName in
            try await confirmAdding(song, to: playlistName)
        }
        switch outcome {
        case let .added(song, playlistName):
            return .result(dialog: "Added “\(song)” to “\(playlistName)”.")
        case let .liked(like):
            return .result(dialog: like.dialog)
        case .declined:
            return .result(dialog: "Nothing was added.")
        }
    }

    /// Asks “Add … to …?” with an Add button. A cancel throws, and the
    /// system ends the intent without a message.
    @MainActor
    private func confirmAdding(_ song: String, to playlistName: String) async throws -> Bool {
        let dialog: IntentDialog = "Add “\(song)” to “\(playlistName)”?"
        if #available(iOS 18.0, *) {
            try await requestConfirmation(actionName: .add, dialog: dialog)
            return true
        }
        return try await $playlist.requestConfirmation(for: playlist, dialog: dialog)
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
