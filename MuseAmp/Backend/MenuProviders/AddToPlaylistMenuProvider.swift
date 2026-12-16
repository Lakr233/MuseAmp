//
//  AddToPlaylistMenuProvider.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AlertController
import MuseAmpDatabaseKit
import UIKit

final class AddToPlaylistMenuProvider {
    private let playlistStore: PlaylistStore
    private weak var viewController: UIViewController?

    init(playlistStore: PlaylistStore, viewController: UIViewController? = nil) {
        self.playlistStore = playlistStore
        self.viewController = viewController
    }

    func menu(
        songsProvider: @escaping () -> [PlaylistEntry],
        playlistsProvider: (() -> [Playlist])? = nil,
        title: String = String(localized: "Add to Playlist"),
        allowsCreatingPlaylist: Bool = true,
        onAdd: ((UUID) -> Void)? = nil,
    ) -> UIMenu {
        let deferred = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self else {
                completion([])
                return
            }

            let playlists = playlistsProvider?() ?? playlistStore.playlists
            let playlistActions: [UIMenuElement] = playlists.map { playlist in
                UIAction(title: playlist.name, image: UIImage(systemName: "music.note.list")) { [weak self] _ in
                    self?.addSongs(songsProvider(), to: playlist.id, onAdd: onAdd)
                }
            }

            var createActions: [UIMenuElement] = []
            if allowsCreatingPlaylist {
                createActions.append(UIAction(
                    title: String(localized: "New Playlist…"),
                    image: UIImage(systemName: "plus"),
                ) { [weak self] _ in
                    self?.presentCreatePlaylistAlert { playlistID in
                        self?.addSongs(songsProvider(), to: playlistID, onAdd: onAdd)
                    }
                })
            }

            completion([playlistActions, createActions].compactMap(MenuSectionProvider.inline))
        }

        return UIMenu(
            title: title,
            image: UIImage(systemName: "text.badge.plus"),
            children: [deferred],
        )
    }

    private func addSongs(_ songs: [PlaylistEntry], to playlistID: UUID, onAdd: ((UUID) -> Void)?) {
        var didAddAny = false
        for song in songs where playlistStore.addSong(song, to: playlistID) {
            didAddAny = true
        }
        if didAddAny {
            onAdd?(playlistID)
        }
    }

    private func presentCreatePlaylistAlert(then handler: @escaping (UUID) -> Void) {
        guard let viewController else {
            return
        }
        let alert = AlertInputViewController(
            title: "New Playlist",
            message: "Enter a name for your playlist.",
            placeholder: "Playlist Name",
            text: "",
        ) { [weak self] name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return
            }
            let playlist = self?.playlistStore.createPlaylist(name: trimmed)
            if let playlist {
                handler(playlist.id)
            } else {
                AppLog.error(self ?? AddToPlaylistMenuProvider.self, "presentCreatePlaylistAlert createPlaylist returned nil")
            }
        }
        viewController.presentOnTop(alert, animated: true)
    }
}
