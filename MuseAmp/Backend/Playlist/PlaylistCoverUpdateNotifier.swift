//
//  PlaylistCoverUpdateNotifier.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

/// Posts `.playlistArtworkDidUpdate` for the playlists whose generated cover
/// may look different after the artwork of some songs changed.
@MainActor
final class PlaylistCoverUpdateNotifier {
    private let playlistStore: PlaylistStore
    private nonisolated(unsafe) var observers: [any NSObjectProtocol] = []

    init(playlistStore: PlaylistStore) {
        self.playlistStore = playlistStore
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .artworkDidUpdate,
            object: nil,
            queue: .main,
        ) { [weak self] notification in
            let trackIDs = notification.userInfo?[AppNotificationUserInfoKey.trackIDs] as? [String] ?? []
            MainActor.assumeIsolated {
                self?.post(containing: Set(trackIDs))
            }
        })
        // A library refresh can add artwork for songs it does not name.
        observers.append(center.addObserver(
            forName: .libraryDidSync,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.post(containing: nil)
            }
        })
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func post(containing trackIDs: Set<String>?) {
        let playlistIDs = playlistStore.playlists.filter { playlist in
            guard playlist.coverImageData == nil, !playlist.songs.isEmpty else { return false }
            guard let trackIDs else { return true }
            return playlist.songs.contains { trackIDs.contains($0.trackID) }
        }.map(\.id)
        guard !playlistIDs.isEmpty else { return }
        NotificationCenter.default.post(
            name: .playlistArtworkDidUpdate,
            object: playlistStore,
            userInfo: [AppNotificationUserInfoKey.playlistIDs: playlistIDs],
        )
    }
}
