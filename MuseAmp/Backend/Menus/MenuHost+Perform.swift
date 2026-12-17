//
//  MenuHost+Perform.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import MuseAmpDatabaseKit
import UIKit

// The verbs the catalogue's actions are written in, carried out with the
// app's stores and presenters. Each one re-reads what it needs: the subject
// is the value captured when the menu opened.

extension MenuHost: MenuPerforming {
    /// What the queue remembers as the source of a play started here.
    var playbackSource: PlaybackSource {
        switch place.screen {
        case let .album(id): .album(id: id)
        case let .playlist(id): .playlist(id)
        case .search: .search(query: nil)
        case .downloads: .downloads
        default: .library
        }
    }

    // MARK: Play

    func play(_ songs: [SongRef], context: [SongRef]) async {
        let controller = environment.playbackController
        if songs.count == 1, let song = songs.first {
            guard hasLocalFile(song) else {
                askToDownload(song)
                return
            }
            let track = playbackTrack(for: song)
            let queue = context.map(playbackTrack(for:))
            if await controller.play(track: track, in: queue, source: playbackSource) {
                PlaybackFeedbackPresenter.presentPlaySuccess(tracks: [track], startIndex: 0)
            } else {
                PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play"))
            }
            return
        }
        let tracks = songs.map(playbackTrack(for:))
        if await controller.play(tracks: tracks, source: playbackSource) {
            PlaybackFeedbackPresenter.presentPlaySuccess(tracks: tracks, startIndex: 0)
        } else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play"))
        }
    }

    func play(_ line: LyricLineRef, context: [SongRef]) async {
        guard hasLocalFile(line.song) else {
            askToDownload(line.song)
            return
        }
        let didStart = await environment.playbackController.play(
            playbackTrack(for: line.song),
            at: line.time ?? 0,
            queueIfIdle: context.map(playbackTrack(for:)),
            source: playbackSource,
        )
        if !didStart {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play from Here"))
        }
    }

    func playNext(_ songs: [SongRef]) async {
        if songs.count == 1, let song = songs.first, !hasLocalFile(song) {
            askToDownload(song)
            return
        }
        let tracks = songs.map(playbackTrack(for:))
        let result = await environment.playbackController.playNext(tracks)
        PlaybackFeedbackPresenter.presentPlayNextResult(result, tracks: tracks)
    }

    func addToQueue(_ songs: [SongRef]) async {
        if songs.count == 1, let song = songs.first, !hasLocalFile(song) {
            askToDownload(song)
            return
        }
        let tracks = songs.map(playbackTrack(for:))
        let count = await environment.playbackController.addToQueue(tracks)
        PlaybackFeedbackPresenter.presentAddToQueueSuccess(count: count, tracks: tracks)
    }

    func playQueue(from index: Int) {
        environment.playbackController.skipToQueueTrack(at: index)
    }

    func restartCurrentSong() {
        environment.playbackController.restartCurrentTrack()
    }

    func removeFromQueue(at index: Int) {
        environment.playbackController.removeFromQueue(at: index)
    }

    func toggleLike(_ song: SongRef) {
        environment.playbackController.toggleLiked(song)
    }

    // MARK: Library

    func addToPlaylist(_ songs: [SongRef], playlistID: UUID) {
        _ = environment.playlistStore.addSongs(songs.map(\.playlistEntry), to: playlistID)
    }

    func addToNewPlaylist(_ songs: [SongRef]) {
        guard let viewController else {
            return
        }
        CreatePlaylistAlertPresenter.present(
            on: viewController,
            store: environment.playlistStore,
            entries: songs.map(\.playlistEntry),
        )
    }

    func download(_ song: SongRef) {
        guard let albumID = song.albumID else {
            AppLog.warning(self, "download skipped: no album ID trackID=\(song.trackID)")
            return
        }
        let request = song.playlistEntry.downloadRequest(albumID: albumID, apiBaseURL: environment.apiClient.baseURL)
        DownloadSubmissionFeedbackPresenter.present(environment.downloadManager.submitRequests([request]))
    }

    func retryDownload(trackID: String) {
        environment.downloadManager.retryFailed(trackID: trackID)
    }

    func allowCellularDownload(trackID: String) {
        environment.downloadManager.allowCellularDownload(trackID: trackID)
    }

    func cancelDownload(trackID: String) {
        environment.downloadManager.cancelTask(trackID: trackID)
    }

    // MARK: Go to

    func goToAlbum(_ song: SongRef) {
        navigator.open(.album(song.albumReference))
    }

    func goToArtist(_ artist: ArtistReference) {
        navigator.open(.artist(artist))
    }

    func showLyrics() {
        onShowLyrics?()
    }

    func showQueue() {
        onShowQueue?()
    }

    // MARK: Share, copy, fix

    func exportSongs(_ songs: [SongRef]) {
        let items = exportItems(for: songs)
        guard !items.isEmpty else { return }
        export.present(items: items)
    }

    func exportLyrics(_ songs: [SongRef]) {
        let items = exportItems(for: songs)
        guard !items.isEmpty else { return }
        export.presentLyricsExport(items: items)
    }

    func reloadLyrics(_ song: SongRef) {
        guard let viewController else {
            return
        }
        LyricsReloadPresenter.reloadLyrics(
            for: song.trackID,
            title: song.title,
            using: environment.lyricsReloadService,
            on: viewController,
        )
    }

    func copy(_ text: String) {
        UIPasteboard.general.string = text
    }

    func repairArtwork(_ song: SongRef) {
        guard let viewController,
              let record = environment.libraryDatabase.trackOrNil(byID: song.trackID)
        else {
            return
        }
        TrackArtworkRepairPresenter.present(
            on: viewController,
            track: record,
            repairService: environment.trackArtworkRepairService,
        )
    }

    // MARK: Remove

    func removeFromPlaylist(_ song: SongRef, playlistID: UUID) {
        guard let entryID = song.entryID else {
            return
        }
        environment.playlistStore.removeSong(entryID: entryID, from: playlistID)
    }

    func deleteFromLibrary(_ songs: [SongRef]) {
        let trackIDs = songs.map(\.trackID)
        guard !trackIDs.isEmpty else {
            return
        }
        environment.libraryDatabase.removeTracks(trackIDs: trackIDs)
        environment.playbackController.removeTracksFromQueue(trackIDs: Set(trackIDs))
        onLibraryChange?()
    }
}

// MARK: - Helpers

extension MenuHost {
    /// Whether the song has a file on this device, read now.
    func hasLocalFile(_ song: SongRef) -> Bool {
        guard let record = environment.libraryDatabase.trackOrNil(byID: song.trackID) else {
            return false
        }
        let fileURL = environment.paths.absoluteAudioURL(for: record.relativePath)
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    /// The queue finds each song's file by its ID, in one read for the
    /// whole list.
    func playbackTrack(for song: SongRef) -> PlaybackTrack {
        PlaybackTrack(
            id: song.trackID,
            title: song.title,
            artistName: song.artistName,
            albumName: song.albumTitle,
            albumID: song.albumID,
            artworkURL: environment.paths.cachedArtworkURL(for: song.trackID),
            durationInSeconds: song.durationMillis.map { TimeInterval($0) / 1000 },
        )
    }

    /// Decision 1: a song without a file asks to download instead of
    /// playing. Nothing plays when the download finishes.
    func askToDownload(_ song: SongRef) {
        guard let viewController else {
            return
        }
        ConfirmationAlertPresenter.present(
            on: viewController,
            title: String(localized: "Download"),
            message: String(localized: "Download this song before playing."),
            confirmTitle: String(localized: "Download"),
        ) { [weak self] in
            self?.download(song)
        }
    }

    private func exportItems(for songs: [SongRef]) -> [SongExportItem] {
        songs.compactMap { song in
            environment.libraryDatabase.trackOrNil(byID: song.trackID)?.exportItem(paths: environment.paths)
        }
    }
}
