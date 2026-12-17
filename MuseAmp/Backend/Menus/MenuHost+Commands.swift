//
//  MenuHost+Commands.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

// The verbs only the menu bar and the keyboard use. The player's go to the
// player, the one place playback is handled. The imports, Select All and
// Delete are the pages' own verbs (`MenuHost+Pages`, `MenuHost+Perform`).

extension MenuHost {
    func togglePlayPause() {
        playbackController.togglePlayPause()
    }

    func skipToNextSong() {
        playbackController.next()
    }

    func skipToPreviousSong() {
        playbackController.previous()
    }

    func shuffleUpcomingSongs() async {
        await playbackController.shuffleUpcomingQueue()
    }

    /// An empty playlist: no songs, so no "Added" message after it.
    func createPlaylist() {
        guard let viewController else {
            AppLog.warning(self, "createPlaylist skipped: no view controller")
            return
        }
        CreatePlaylistAlertPresenter.present(on: viewController, store: environment.playlistStore)
    }
}
