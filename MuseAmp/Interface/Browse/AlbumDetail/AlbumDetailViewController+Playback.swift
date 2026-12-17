//
//  AlbumDetailViewController+Playback.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import UIKit

// MARK: - Playback Actions

extension AlbumDetailViewController {
    /// Every way this page starts or queues playback builds its tracks here.
    /// The page's songs carry no device cover (`catalogArtwork`), so the
    /// cover comes from the artwork cache, as it does on every other list.
    func playbackTrack(for song: CatalogSong) -> PlaybackTrack {
        song.playbackTrack(apiClient: apiClient, cachedArtworkURL: environment.paths.cachedArtworkURL(for: song.id))
    }

    /// The downloaded songs in album order, from one library query.
    func downloadedAlbumPlaybackTracks() -> [PlaybackTrack] {
        let downloaded = environment.downloadStore.downloadedTrackIDs(among: tracks.map(\.id))
        return tracks.filter { downloaded.contains($0.id) }.map(playbackTrack(for:))
    }
}
