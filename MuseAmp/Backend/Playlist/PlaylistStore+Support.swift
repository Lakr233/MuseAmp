//
//  PlaylistStore+Support.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AVFoundation
import Combine
import Foundation
import MuseAmpDatabaseKit
import UIKit

extension PlaylistStore {
    func bindDatabaseEvents() {
        databaseManager.events
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard case .playlistsChanged = event else {
                    return
                }
                guard let self else {
                    return
                }
                let previousPlaylists = playlists
                reload()
                notifyIfNeeded(previousPlaylists: previousPlaylists)
            }
            .store(in: &cancellables)
    }

    var likedSongsPlaylistDefaultName: String {
        String(localized: "Liked Songs")
    }

    func send(_ command: LibraryCommand) throws -> LibraryCommandResult {
        try databaseManager.sendSynchronously(command)
    }

    func syncLikedSongsNameToCurrentLocale() {
        guard let playlist = likedSongsPlaylist(),
              playlist.name != likedSongsPlaylistDefaultName
        else {
            return
        }
        do {
            _ = try send(.renamePlaylist(id: playlist.id, name: likedSongsPlaylistDefaultName))
            reload()
        } catch {
            AppLog.error(self, "syncLikedSongsNameToCurrentLocale rename failed error=\(error)")
        }
    }

    @discardableResult
    func ensureLikedSongsPlaylist() -> Playlist? {
        if let playlist = likedSongsPlaylist() {
            backfillLikedSongsPlaylistMetadataIfNeeded(playlist)
            return likedSongsPlaylist()
        }

        _ = createPlaylist(
            id: Playlist.likedSongsPlaylistID,
            name: likedSongsPlaylistDefaultName,
            coverImageData: Self.makeLikedSongsCoverPNGData(),
        )
        return likedSongsPlaylist()
    }

    func backfillLikedSongsPlaylistMetadataIfNeeded(_ playlist: Playlist) {
        guard playlist.isLikedSongsPlaylist else {
            return
        }

        let shouldUpdateName = playlist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shouldUpdateCover = playlist.coverImageData == nil
        guard shouldUpdateName || shouldUpdateCover else {
            return
        }

        let previousPlaylists = playlists
        if shouldUpdateName {
            do {
                _ = try send(.renamePlaylist(id: playlist.id, name: likedSongsPlaylistDefaultName))
            } catch {
                AppLog.error(
                    self, "backfillLikedSongsPlaylistMetadataIfNeeded rename failed error=\(error)",
                )
            }
        }
        if shouldUpdateCover {
            do {
                _ = try send(
                    .updatePlaylistCover(id: playlist.id, imageData: Self.makeLikedSongsCoverPNGData()),
                )
            } catch {
                AppLog.error(
                    self, "backfillLikedSongsPlaylistMetadataIfNeeded cover update failed error=\(error)",
                )
            }
        }
        reload()
        notifyIfNeeded(previousPlaylists: previousPlaylists)
    }

    func notifyIfNeeded(previousPlaylists: [Playlist]) {
        guard playlists != previousPlaylists else {
            return
        }
        NotificationCenter.default.post(name: .playlistsDidChange, object: self)
    }

    @discardableResult
    func performMutation(
        action: String,
        pruneLikedPlaylistIfNeededFor playlistID: UUID? = nil,
        operation: () throws -> Void,
    ) -> Bool {
        let previousPlaylists = playlists
        var succeeded = false
        do {
            try operation()
            succeeded = true
        } catch {
            AppLog.error(self, "\(action) failed error=\(error)")
        }
        reload()

        if playlistID == Playlist.likedSongsPlaylistID,
           likedSongsPlaylist()?.songs.isEmpty == true
        {
            do {
                _ = try send(.deletePlaylist(id: Playlist.likedSongsPlaylistID))
            } catch {
                AppLog.error(self, "performMutation prune liked playlist failed error=\(error)")
            }
            reload()
        }

        notifyIfNeeded(previousPlaylists: previousPlaylists)
        return succeeded
    }

    private static func makeLikedSongsCoverPNGData() -> Data? {
        let canvasSize = CGSize(width: 1024, height: 1024)
        let symbolSideLength: CGFloat = 512
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1

        let image = UIGraphicsImageRenderer(size: canvasSize, format: format).image { context in
            (UIColor(named: "AccentColor") ?? .systemPink).setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: canvasSize))

            let heartRect = CGRect(
                x: (canvasSize.width - symbolSideLength) / 2,
                y: (canvasSize.height - symbolSideLength) / 2,
                width: symbolSideLength,
                height: symbolSideLength,
            )
            let configuration = UIImage.SymbolConfiguration(pointSize: symbolSideLength, weight: .regular)
            if let heartImage = UIImage(systemName: "heart.fill", withConfiguration: configuration)?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            {
                let drawRect = heartImage.size.width > 0 && heartImage.size.height > 0
                    ? AVMakeRect(aspectRatio: heartImage.size, insideRect: heartRect)
                    : heartRect
                heartImage.draw(in: drawRect)
            }
        }
        return image.pngData()
    }
}
