//
//  ArtistsViewController+Menu.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

extension ArtistsViewController {
    /// Open Artist, the play actions and Copy Name (UI 3). The songs are
    /// read when the menu opens; the play actions are left out when none is
    /// downloaded.
    func menu(for artist: LibraryArtist) -> UIMenu {
        let open = UIAction(
            title: String(localized: "Open Artist"),
            image: UIImage(systemName: "chevron.forward"),
        ) { [weak self] _ in
            self?.open(artist)
        }
        let name = artist.name.nilIfEmpty ?? String(localized: "Unknown Artist")
        let copy = CopyMenuProvider.copyAction(
            title: String(localized: "Copy Name"),
            symbol: "square.on.square",
            value: name,
        )
        return UIMenu(title: name, children: [
            UIMenu(options: .displayInline, children: [open]),
            UIMenu(options: .displayInline, children: [playActions(for: artist)]),
            UIMenu(options: .displayInline, children: [copy]),
        ])
    }

    private func playActions(for artist: LibraryArtist) -> UIMenuElement {
        let key = artist.key
        let databaseManager = environment.databaseManager
        let paths = environment.paths
        let source = PlaybackSource.adHoc(name: artist.name.nilIfEmpty ?? String(localized: "Unknown Artist"))
        return UIDeferredMenuElement.uncached { [weak self] completion in
            Task { @MainActor in
                let rows: [LibrarySongRow]
                do {
                    rows = try await databaseManager.read { try $0.artistPlaybackQueue(key: key) }
                } catch {
                    AppLog.error("ArtistsViewController", "playActions read failed error=\(error)")
                    rows = []
                }
                guard let self, !rows.isEmpty else {
                    completion([])
                    return
                }
                let tracks = rows.map { $0.playbackTrack(paths: paths) }
                let playback = self.menus.playback
                completion([
                    playback.makePlayAction(
                        title: String(localized: "Play"),
                        symbol: "play.fill",
                        perform: { await $0.play(tracks: tracks, source: source) },
                        onSuccess: { PlaybackFeedbackPresenter.presentPlaySuccess(tracks: tracks, startIndex: 0) },
                    ),
                    playback.makePlayAction(
                        title: String(localized: "Shuffle"),
                        symbol: "shuffle",
                        perform: { await $0.play(tracks: tracks, source: source, shuffle: true) },
                        onSuccess: { PlaybackFeedbackPresenter.presentPlaySuccess(tracks: tracks, shuffle: true) },
                    ),
                    playback.makePlayNextAction(tracks: tracks),
                    playback.makeAddToQueueAction(tracks: tracks),
                ])
            }
        }
    }
}
