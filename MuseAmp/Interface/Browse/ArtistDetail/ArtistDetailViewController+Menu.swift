//
//  ArtistDetailViewController+Menu.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

extension ArtistDetailViewController {
    /// The (...) menu: Play Next, Add to Queue, Add to Playlist, Copy Artist Name
    /// (UI 4). No "download everything": one tap could queue hundreds of
    /// files.
    func buildNavigationMenu() -> UIMenu {
        var sections: [UIMenuElement] = []
        if !playbackRows.isEmpty {
            let tracks = playbackTracks()
            sections.append(UIMenu(options: .displayInline, children: [
                menus.playback.makePlayNextAction(tracks: tracks),
                menus.playback.makeAddToQueueAction(tracks: tracks),
            ]))
            if !environment.playlistStore.playlists.isEmpty {
                sections.append(UIMenu(options: .displayInline, children: [
                    menus.playlist.menu(songsProvider: { [weak self] in
                        self?.playbackRows.map(\.playlistEntry) ?? []
                    }),
                ]))
            }
        }
        sections.append(UIMenu(options: .displayInline, children: [
            CopyMenuProvider.copyAction(
                title: String(localized: "Copy Artist Name"),
                symbol: "square.on.square",
                value: artist.displayName,
            ),
        ]))
        return UIMenu(children: sections)
    }

    func playbackTracks() -> [PlaybackTrack] {
        let paths = environment.paths
        return playbackRows.map { $0.playbackTrack(paths: paths) }
    }

    /// Downloaded songs, newest album first, in track order (UI 4). Read
    /// again at the tap, so it never plays a list from before an import.
    func playArtist(shuffle: Bool) {
        let key = reference.key
        let databaseManager = environment.databaseManager
        let paths = environment.paths
        let source = playbackSource
        Task { @MainActor [weak self] in
            let rows: [LibrarySongRow]
            do {
                rows = try await databaseManager.read { try $0.artistPlaybackQueue(key: key) }
            } catch {
                AppLog.error("ArtistDetailViewController", "playArtist read failed error=\(error)")
                rows = self?.playbackRows ?? []
            }
            guard let self else { return }
            let tracks = rows.map { $0.playbackTrack(paths: paths) }
            let title = shuffle ? String(localized: "Shuffle Play") : String(localized: "Play")
            guard !tracks.isEmpty else {
                PlaybackFeedbackPresenter.presentFailure(title: title)
                return
            }
            let didPlay = await environment.playbackController.play(tracks: tracks, source: source, shuffle: shuffle)
            if didPlay {
                PlaybackFeedbackPresenter.presentPlaySuccess(tracks: tracks, shuffle: shuffle)
            } else {
                PlaybackFeedbackPresenter.presentFailure(title: title)
            }
        }
    }
}
