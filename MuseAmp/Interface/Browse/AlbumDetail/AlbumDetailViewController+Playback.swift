//
//  AlbumDetailViewController+Playback.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import UIKit

// MARK: - Playback Actions

extension AlbumDetailViewController {
    func albumPlaybackTracks() -> [PlaybackTrack] {
        tracks.map { $0.playbackTrack(apiClient: apiClient) }
    }

    /// The downloaded songs in album order, from one library query.
    func downloadedAlbumPlaybackTracks() -> [PlaybackTrack] {
        let downloaded = environment.downloadStore.downloadedTrackIDs(among: tracks.map(\.id))
        return tracks.filter { downloaded.contains($0.id) }.map { $0.playbackTrack(apiClient: apiClient) }
    }

    func downloadedPlaybackTrack(for track: CatalogSong) -> PlaybackTrack? {
        guard environment.downloadStore.isDownloaded(trackID: track.id) else {
            return nil
        }
        return track.playbackTrack(apiClient: apiClient)
    }

    /// Plays the downloaded songs; a partly downloaded album plays what it
    /// has (UI 7.2).
    func playAlbum(shuffle: Bool = false) {
        let playbackTracks = downloadedAlbumPlaybackTracks()
        guard !playbackTracks.isEmpty else {
            presentDownloadAllTracksAlert()
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let didPlay = await environment.playbackController.play(
                tracks: playbackTracks,
                source: .album(id: album.id),
                shuffle: shuffle,
            )
            if didPlay {
                PlaybackFeedbackPresenter.presentPlaySuccess(tracks: playbackTracks, shuffle: shuffle)
            } else {
                let title = shuffle ? String(localized: "Shuffle Play") : String(localized: "Play")
                PlaybackFeedbackPresenter.presentFailure(title: title)
            }
        }
    }

    func queueDownloadedAlbumTracks(playNext: Bool) {
        let playbackTracks = downloadedAlbumPlaybackTracks()
        guard !playbackTracks.isEmpty else {
            presentDownloadAllTracksAlert()
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if playNext {
                let result = await environment.playbackController.playNext(playbackTracks)
                PlaybackFeedbackPresenter.presentPlayNextResult(result, tracks: playbackTracks)
            } else {
                let count = await environment.playbackController.addToQueue(playbackTracks)
                PlaybackFeedbackPresenter.presentAddToQueueSuccess(count: count, tracks: playbackTracks)
            }
        }
    }

    func presentDownloadAllTracksAlert() {
        let missingCount = max(tracks.count - downloadedTrackCount, 0)
        AppLog.info(self, "presentDownloadAllTracksAlert albumID=\(album.id) missingCount=\(missingCount)")
        let message = if missingCount > 0 {
            String(localized: "This album still has \(missingCount) songs that are not downloaded. Download all songs before playing.")
        } else {
            String(localized: "Download all songs before playing this album.")
        }

        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Download All Songs"),
            message: message,
            confirmTitle: String(localized: "Download All"),
        ) { [weak self] in
            self?.saveToLibrary()
        }
    }

    func presentDownloadTrackAlert(for track: CatalogSong) {
        let isDownloaded = environment.downloadStore.isDownloaded(trackID: track.id)
        AppLog.info(self, "presentDownloadTrackAlert trackID=\(track.id) isDownloaded=\(isDownloaded)")
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Download"),
            message: String(localized: "Download this song before playing."),
            confirmTitle: String(localized: "Download"),
        ) { [weak self] in
            self?.saveTrackToLibrary(track)
        }
    }
}
