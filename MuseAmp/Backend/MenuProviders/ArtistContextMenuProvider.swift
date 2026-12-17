//
//  ArtistContextMenuProvider.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

/// The menu of an artist in the library, the same in the Artists list and
/// in Search (UI 3): Open Artist, the play actions and Copy Artist Name.
/// The songs are read when the menu opens, through
/// `artistPlaybackQueue(key:)`, so both screens play the same order; the
/// play actions are left out when none of them is downloaded.
@MainActor
final class ArtistContextMenuProvider {
    private let environment: AppEnvironment
    private let menus: MediaMenuDependencies

    init(environment: AppEnvironment, menus: MediaMenuDependencies) {
        self.environment = environment
        self.menus = menus
    }

    func menu(for artist: ArtistReference, onOpen: @escaping () -> Void) -> UIMenu {
        let open = UIAction(
            title: String(localized: "Open Artist"),
            image: UIImage(systemName: "chevron.forward"),
        ) { _ in
            onOpen()
        }
        let name = artist.name.nilIfEmpty ?? String(localized: "Unknown Artist")
        let copy = CopyMenuProvider.copyAction(
            title: String(localized: "Copy Artist Name"),
            symbol: "square.on.square",
            value: name,
        )
        return UIMenu(title: name, children: [
            UIMenu(options: .displayInline, children: [open]),
            UIMenu(options: .displayInline, children: [playActions(forKey: artist.key, name: name)]),
            UIMenu(options: .displayInline, children: [copy]),
        ])
    }

    private func playActions(forKey key: String, name: String) -> UIMenuElement {
        let databaseManager = environment.databaseManager
        let paths = environment.paths
        let source = PlaybackSource.adHoc(name: name)
        return UIDeferredMenuElement.uncached { [weak self] completion in
            Task { @MainActor in
                let rows: [LibrarySongRow]
                do {
                    rows = try await databaseManager.read { try $0.artistPlaybackQueue(key: key) }
                } catch {
                    AppLog.error("ArtistContextMenuProvider", "playActions read failed error=\(error)")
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
