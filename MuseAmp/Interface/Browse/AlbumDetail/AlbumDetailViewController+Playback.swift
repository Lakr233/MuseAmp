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

    func albumPlaybackTracks() -> [PlaybackTrack] {
        tracks.map(playbackTrack(for:))
    }

    /// The downloaded songs in album order, from one library query.
    func downloadedAlbumPlaybackTracks() -> [PlaybackTrack] {
        let downloaded = environment.downloadStore.downloadedTrackIDs(among: tracks.map(\.id))
        return tracks.filter { downloaded.contains($0.id) }.map(playbackTrack(for:))
    }

    func downloadedPlaybackTrack(for track: CatalogSong) -> PlaybackTrack? {
        guard environment.downloadStore.isDownloaded(trackID: track.id) else {
            return nil
        }
        return playbackTrack(for: track)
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
