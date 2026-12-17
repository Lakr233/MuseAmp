//
//  PlaylistDetailViewController+Actions.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

extension PlaylistDetailViewController {
    /// The host forwards the tap to the player, or offers the download:
    /// playback never falls back to another song in the playlist.
    func playSong(at index: Int) {
        guard let playlist,
              playlist.songs.indices.contains(index)
        else { return }
        let entry = playlist.songs[index]
        let allTracks = playlistPlaybackTracks()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await menus.performPrimaryAction(
                on: SongRef(entry),
                as: allTracks[index],
                at: index,
                in: { allTracks },
                start: .playList,
            )
        }
    }

    func playlistPlaybackTracks() -> [PlaybackTrack] {
        playlist?.songs.map(playbackTrack(for:)) ?? []
    }

    func exportItem(for entry: PlaylistEntry) -> SongExportItem? {
        guard let track = environment.libraryDatabase.trackOrNil(byID: entry.trackID) else { return nil }
        return track.exportItem(
            paths: environment.paths,
            displayArtist: entry.artistName,
            displayTitle: entry.title,
            displayAlbumName: entry.albumTitle,
            artworkURL: entry.artworkURL.flatMap { environment.apiClient.mediaURL(from: $0, width: 600, height: 600) },
        )
    }

    /// The resolver prefers the library's album for a downloaded song.
    func openAlbum(for entry: PlaylistEntry) {
        menus.navigator.open(.album(AlbumReference(entry: entry)))
    }

    func generatedCoverImage(for playlist: Playlist, sideLength: CGFloat, shuffled: Bool = false) async -> UIImage? {
        await environment.playlistCoverArtworkCache.cachedOrRenderedImage(
            for: playlist,
            sideLength: sideLength,
            scale: UIScreen.main.scale,
            shuffled: shuffled,
            paths: environment.paths,
            apiBaseURL: environment.apiClient.baseURL,
        )
    }
}
