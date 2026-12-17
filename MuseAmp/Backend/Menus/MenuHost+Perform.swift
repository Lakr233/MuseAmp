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
        if let playbackSourceProvider {
            return playbackSourceProvider()
        }
        return switch place.screen {
        case let .album(id): .album(id: id)
        case let .playlist(id): .playlist(id)
        case .search: .search(query: nil)
        case .downloads: .downloads
        default: .library
        }
    }

    // MARK: Play

    /// One song plays within the list on screen; the list keeps only its
    /// downloaded songs (lists play what they have, UI 7.2). A song
    /// without a file asks to download instead (decision 1).
    func play(_ songs: [SongRef], context: [SongRef]) async {
        let controller = environment.playbackController
        if songs.count == 1, let song = songs.first {
            guard hasLocalFile(song) else {
                askToDownload(song)
                return
            }
            let queue = playableTracks(for: context.isEmpty ? [song] : context)
            let track = queue.first { $0.id == song.trackID } ?? playbackTrack(for: song)
            if await controller.play(track: track, in: queue, source: playbackSource) {
                PlaybackFeedbackPresenter.presentPlaySuccess(tracks: [track], startIndex: 0)
            } else {
                PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play"))
            }
            return
        }
        let tracks = playableTracks(for: songs)
        guard !tracks.isEmpty else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play"))
            return
        }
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
        let queue = playableTracks(for: context.isEmpty ? [line.song] : context)
        let didStart = await environment.playbackController.play(
            queue.first { $0.id == line.song.trackID } ?? playbackTrack(for: line.song),
            at: line.time ?? 0,
            queueIfIdle: queue,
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
        let tracks = playableTracks(for: songs)
        guard !tracks.isEmpty else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play Next"))
            return
        }
        let result = await environment.playbackController.playNext(tracks)
        PlaybackFeedbackPresenter.presentPlayNextResult(result, tracks: tracks)
    }

    func addToQueue(_ songs: [SongRef]) async {
        if songs.count == 1, let song = songs.first, !hasLocalFile(song) {
            askToDownload(song)
            return
        }
        let tracks = playableTracks(for: songs)
        guard !tracks.isEmpty else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Add to Queue"))
            return
        }
        let count = await environment.playbackController.addToQueue(tracks)
        PlaybackFeedbackPresenter.presentAddToQueueSuccess(count: count, tracks: tracks)
    }

    func playQueue(from index: Int) {
        environment.playbackController.skipToQueueTrack(at: index)
    }

    /// The song at that row now, as the queue holds it.
    func playQueueItemNext(at index: Int) async {
        let controller = environment.playbackController
        let queue = controller.latestSnapshot.queue
        guard queue.indices.contains(index) else {
            AppLog.warning(self, "playQueueItemNext skipped: index \(index) out of \(queue.count)")
            return
        }
        let track = queue[index]
        let result = await controller.playNext([track])
        PlaybackFeedbackPresenter.presentPlayNextResult(result, tracks: [track])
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

    /// Adds the songs, even to a playlist that holds them already (owner's
    /// call: duplicates are allowed). Liked Songs is the exception: picking
    /// it likes the songs not liked yet, so a song is never liked twice.
    func addToPlaylist(_ songs: [SongRef], playlistID: UUID) {
        let store = environment.playlistStore
        guard !songs.isEmpty, let playlist = store.playlist(for: playlistID) else {
            AppLog.warning(self, "addToPlaylist skipped: playlist gone id=\(playlistID.uuidString)")
            PlaylistFeedbackPresenter.presentFailure()
            return
        }
        if playlist.isLikedSongsPlaylist {
            for song in songs where !store.isLiked(trackID: song.trackID) {
                environment.playbackController.toggleLiked(song)
            }
        } else {
            store.addSongs(songs.map(\.playlistEntry), to: playlistID)
        }
        PlaylistFeedbackPresenter.presentAdded(songs, to: playlist.name)
    }

    /// Asks for a name, then creates the playlist with the songs in one
    /// write (B15).
    func addToNewPlaylist(_ songs: [SongRef]) {
        guard let viewController else {
            return
        }
        CreatePlaylistAlertPresenter.present(
            on: viewController,
            store: environment.playlistStore,
            entries: songs.map(\.playlistEntry),
        ) { playlist in
            PlaylistFeedbackPresenter.presentAdded(songs, to: playlist.name)
        }
    }

    /// Downloads come by album. A song stored without its album (an older
    /// playlist row) asks the server for it first.
    func download(_ song: SongRef) async {
        var albumID = song.albumID.flatMap { $0.isKnownAlbumID ? $0 : nil }
        if albumID == nil {
            albumID = try? await environment.apiClient.song(id: song.trackID)?
                .relationships?.albums?.data.first?.id.nilIfEmpty
        }
        guard let albumID else {
            AppLog.warning(self, "download skipped: no album ID trackID=\(song.trackID)")
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Download"))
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
        open(.album(song.albumReference))
    }

    func goToArtist(_ artist: ArtistReference) {
        open(.artist(artist))
    }

    private func open(_ destination: LibraryNavigator.Destination) {
        if let onOpen {
            onOpen(destination)
        } else {
            navigator.open(destination)
        }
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
        onDeleteFromLibrary?(songs)
        environment.libraryDatabase.removeTracks(trackIDs: trackIDs)
        environment.playbackController.removeTracksFromQueue(trackIDs: Set(trackIDs))
        onLibraryChange?()
    }
}

// MARK: - Helpers

extension MenuHost {
    /// Whether the song has a file on this device, read now.
    func hasLocalFile(_ song: SongRef) -> Bool {
        environment.downloadStore.isDownloaded(trackID: song.trackID)
    }

    /// The songs of the library among these, in order, each with its file:
    /// one query for the whole list. Songs not downloaded are left out, so
    /// a list plays what it has.
    func playableTracks(for songs: [SongRef]) -> [PlaybackTrack] {
        guard !songs.isEmpty else {
            return []
        }
        let relativePaths: [String: String]
        do {
            relativePaths = try environment.libraryDatabase.relativePaths(forTrackIDs: songs.map(\.trackID))
        } catch {
            AppLog.error(self, "playableTracks failed count=\(songs.count): \(error)")
            return []
        }
        return songs.compactMap { song in
            relativePaths[song.trackID].map { path in
                playbackTrack(for: song, localFileURL: environment.paths.absoluteAudioURL(for: path))
            }
        }
    }

    /// The queue finds a song's file by its ID when `localFileURL` is nil.
    func playbackTrack(for song: SongRef, localFileURL: URL? = nil) -> PlaybackTrack {
        PlaybackTrack(
            id: song.trackID,
            title: song.title,
            artistName: song.artistName,
            albumName: song.albumTitle,
            albumID: song.albumID,
            artworkURL: environment.paths.cachedArtworkURL(for: song.trackID),
            durationInSeconds: song.durationMillis.map { TimeInterval($0) / 1000 },
            localFileURL: localFileURL,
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
            Task { @MainActor [weak self] in
                await self?.download(song)
            }
        }
    }

    private func exportItems(for songs: [SongRef]) -> [SongExportItem] {
        songs.compactMap { song in
            environment.libraryDatabase.trackOrNil(byID: song.trackID)?.exportItem(paths: environment.paths)
        }
    }
}
