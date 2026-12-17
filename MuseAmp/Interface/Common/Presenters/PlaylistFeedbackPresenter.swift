//
//  PlaylistFeedbackPresenter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import SPIndicator

/// What adding songs to a playlist says (B9). A playlist that holds a song
/// already takes another copy, so there is no "already in" message.
@MainActor
enum PlaylistFeedbackPresenter {
    static func presentAdded(_ songs: [SongRef], to playlistName: String) {
        guard !songs.isEmpty else { return }
        SPIndicator.present(
            title: addedTitle(count: songs.count, playlistName: playlistName),
            message: songs.count == 1 ? songs[0].title.sanitizedTrackTitle : "",
            preset: .done,
        )
    }

    static func addedTitle(count: Int, playlistName: String) -> String {
        count == 1
            ? String(localized: "Added to \(playlistName)")
            : String(localized: "Added \(count) Songs to \(playlistName)")
    }

    /// Liked Songs picked for songs already liked: nothing changed, so it
    /// does not say "Added to" (L7).
    static func presentAlreadyLiked(_ songs: [SongRef]) {
        guard !songs.isEmpty else { return }
        SPIndicator.present(
            title: String(localized: "Already Liked"),
            message: songs.count == 1 ? songs[0].title.sanitizedTrackTitle : "",
            preset: .done,
        )
    }

    static func presentFailure() {
        SPIndicator.present(
            title: String(localized: "Add to Playlist"),
            message: String(localized: "Playlist not found"),
            preset: .error,
        )
    }
}
