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

    /// Play on one song goes through the player's primary action, as a
    /// tap on its row does: the current song starts again or opens Now
    /// Playing (the 3 s rule), another song plays within the list on
    /// screen. A list plays its downloaded songs (UI 7.2).
    func play(_ songs: [SongRef], context: [SongRef]) async {
        if songs.count == 1, let song = songs.first {
            let list = context.isEmpty ? [song] : context
            // A playlist row is found by its entry, so a song listed twice
            // plays from the row the menu is on.
            let index = song.entryID.flatMap { entryID in list.firstIndex { $0.entryID == entryID } }
                ?? list.firstIndex { $0.trackID == song.trackID }
            await performPrimaryAction(
                on: song,
                at: index,
                in: { list.map { self.playbackTrack(for: $0) } },
                start: .playList,
            )
            return
        }
        let tracks = songs.map { playbackTrack(for: $0) }
        guard !tracks.isEmpty else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play"))
            return
        }
        if await playbackController.play(tracks: tracks, source: playbackSource) {
            PlaybackFeedbackPresenter.presentPlaySuccess(tracks: tracks, startIndex: 0)
        } else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play"))
        }
    }

    /// A tap on a song row that may have no file (album and playlist
    /// pages), and Play on one song: the player's primary action (#67), and
    /// for a song without a file the download offer, made here only.
    /// - Parameters:
    ///   - song: The tapped song.
    ///   - track: The song as the page plays it; nil builds it from `song`.
    ///   - index: Its position in `list`; nil finds it by ID.
    ///   - list: The songs to play, read only when they are played.
    @discardableResult
    func performPrimaryAction(
        on song: SongRef,
        as track: PlaybackTrack? = nil,
        at index: Int? = nil,
        in list: () -> [PlaybackTrack],
        start: SongTapStart = .playOrQueueNext,
    ) async -> SongTapResult {
        let controller = playbackController
        // The current song restarts or opens Now Playing whatever it is.
        guard controller.currentTrackTapAction(for: song.trackID) != nil || hasLocalFile(song) else {
            AppLog.info(self, "performPrimaryAction: no file, offering the download trackID=\(song.trackID)")
            offerDownload(song)
            return .unplayable
        }
        let result = await controller.performPrimaryAction(
            on: track ?? playbackTrack(for: song),
            at: index,
            in: list,
            source: playbackSource,
            start: start,
        )
        if result == .unplayable, start == .playList {
            // Listed as downloaded, but the player found no file.
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play"))
        }
        return result
    }

    /// Play from Here always starts at the line, the current song too.
    func play(_ line: LyricLineRef, context: [SongRef]) async {
        guard hasLocalFile(line.song) else {
            offerDownload(line.song)
            return
        }
        let queue = (context.isEmpty ? [line.song] : context).map { playbackTrack(for: $0) }
        let didStart = await playbackController.play(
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
            offerDownload(song)
            return
        }
        let tracks = songs.map { playbackTrack(for: $0) }
        guard !tracks.isEmpty else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play Next"))
            return
        }
        let result = await playbackController.playNext(tracks)
        PlaybackFeedbackPresenter.presentPlayNextResult(result, tracks: tracks)
    }

    func addToQueue(_ songs: [SongRef]) async {
        if songs.count == 1, let song = songs.first, !hasLocalFile(song) {
            offerDownload(song)
            return
        }
        let tracks = songs.map { playbackTrack(for: $0) }
        guard !tracks.isEmpty else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Add to Queue"))
            return
        }
        let count = await playbackController.addToQueue(tracks)
        guard count > 0 else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Add to Queue"))
            return
        }
        PlaybackFeedbackPresenter.presentAddToQueueSuccess(count: count, tracks: tracks)
    }

    func playQueue(from index: Int) {
        playbackController.skipToQueueTrack(at: index)
    }

    /// The song at that row now, as the queue holds it.
    func playQueueItemNext(at index: Int) async {
        let controller = playbackController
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
        playbackController.restartCurrentTrack()
    }

    func removeFromQueue(at index: Int) {
        playbackController.removeFromQueue(at: index)
    }

    func toggleLike(_ song: SongRef) {
        playbackController.toggleLiked(song)
    }

    // MARK: Library

    /// Adds the songs, even to a playlist that holds them already (owner's
    /// call: duplicates are allowed). Liked Songs is the exception: picking
    /// it likes the songs not liked yet, so a song is never liked twice.
    func addToPlaylist(_ songs: [SongRef], playlistID: UUID) {
        let store = environment.playlistStore
        // An artist's songs are read when picked, and it may have none.
        guard !songs.isEmpty else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Add to Playlist"))
            return
        }
        guard let playlist = store.playlist(for: playlistID) else {
            AppLog.warning(self, "addToPlaylist skipped: playlist gone id=\(playlistID.uuidString)")
            PlaylistFeedbackPresenter.presentFailure()
            return
        }
        guard playlist.isLikedSongsPlaylist else {
            store.addSongs(songs.map(\.playlistEntry), to: playlistID)
            PlaylistFeedbackPresenter.presentAdded(songs, to: playlist.name)
            return
        }
        // One write for the whole list (review-p3 H2). The toast names only
        // the songs that were not liked yet (L7).
        guard let newlyLiked = playbackController.like(songs) else {
            AppLog.warning(self, "addToPlaylist failed to like count=\(songs.count)")
            PlaylistFeedbackPresenter.presentFailure()
            return
        }
        guard !newlyLiked.isEmpty else {
            PlaylistFeedbackPresenter.presentAlreadyLiked(songs)
            return
        }
        PlaylistFeedbackPresenter.presentAdded(newlyLiked, to: playlist.name)
    }

    /// Asks for a name, then creates the playlist with the songs in one
    /// write (B15).
    func addToNewPlaylist(_ songs: [SongRef], name: String) {
        guard let viewController else {
            return
        }
        // An artist's songs are read when picked, and it may have none.
        guard !songs.isEmpty else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "New Playlist…"))
            return
        }
        CreatePlaylistAlertPresenter.present(
            on: viewController,
            store: environment.playlistStore,
            initialName: name,
            entries: songs.map(\.playlistEntry),
        ) { playlist in
            // New Playlist… in the Playlists "…" makes an empty one.
            guard !songs.isEmpty else { return }
            PlaylistFeedbackPresenter.presentAdded(songs, to: playlist.name)
        }
    }

    func download(_ song: SongRef) async {
        guard let request = await downloadRequest(for: song) else {
            AppLog.warning(self, "download skipped: no album ID trackID=\(song.trackID)")
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Download"))
            return
        }
        DownloadSubmissionFeedbackPresenter.present(environment.downloadManager.submitRequests([request]))
    }

    /// Downloads come by album, with the cover signed for this session from
    /// the song's cover art ID (H1). A song stored without its album or a
    /// cover (an older playlist row) asks the server for the song first.
    /// The signed URL lives only in the request; nothing stores it.
    func downloadRequest(for song: SongRef) async -> SongDownloadRequest? {
        let apiClient = environment.apiClient
        var albumID = song.albumID.flatMap { $0.isKnownAlbumID ? $0 : nil }
        var artworkURL = song.coverArtID.flatMap { apiClient.artworkURL(coverArtID: $0, width: 600, height: 600) }
            ?? apiClient.mediaURL(from: song.artworkURL, width: 600, height: 600)
        if albumID == nil || artworkURL == nil, let serverSong = try? await apiClient.song(id: song.trackID) {
            albumID = albumID ?? serverSong.relationships?.albums?.data.first?.id.nilIfEmpty
            artworkURL = artworkURL ?? apiClient.mediaURL(from: serverSong.attributes.artwork?.url, width: 600, height: 600)
        }
        guard let albumID else {
            return nil
        }
        return SongDownloadRequest(
            trackID: song.trackID,
            albumID: albumID,
            title: song.title,
            artistName: song.artistName,
            albumName: song.albumTitle,
            artworkURL: artworkURL,
        )
    }

    func retryDownload(trackID: String) {
        environment.downloadManager.retryFailed(trackID: trackID)
    }

    /// Asks before it uses cellular data, from the menu and from a tap on
    /// the row alike (L3).
    func allowCellularDownload(trackID: String) {
        let manager = environment.downloadManager
        guard let viewController, let task = manager.tasks[trackID] else {
            return
        }
        var message = String(localized: "Are you sure you want to download now?")
        if environment.networkMonitor.connectionType == .cellular {
            message += "\n\n" + String(localized: "This will use cellular data.")
        }
        ConfirmationAlertPresenter.present(
            on: viewController,
            title: task.title,
            message: message,
            confirmTitle: String(localized: "Download"),
        ) { [weak manager] in
            manager?.allowCellularDownload(trackID: trackID)
        }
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
        } else if place.showsPlayingSong {
            navigator.openFromPlayer(destination)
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
        export.present(items: items, barButtonItem: barButtonAnchor)
    }

    func exportLyrics(_ songs: [SongRef]) {
        let items = exportItems(for: songs)
        guard !items.isEmpty else { return }
        export.presentLyricsExport(items: items, barButtonItem: barButtonAnchor)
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
        // On the playlist page the row goes too, as "Delete Song" did.
        if let playlistID = place.playlistID {
            for entryID in songs.compactMap(\.entryID) {
                environment.playlistStore.removeSong(entryID: entryID, from: playlistID)
            }
        }
        // Select mode ends once the selection is gone, as before.
        if place.isSelecting {
            pageCommand(.endSelecting)
        }
        // The files and rows go off the main thread, so a large delete
        // never holds the screen (review-p4 M2); the queue and the screen
        // follow once they are gone. The queue keeps every song it did not
        // name, a streamed one playing included.
        let database = environment.libraryDatabase
        let playbackController = playbackController
        lastDeletion = Task { @MainActor [weak self] in
            await database.removeTracksInBackground(trackIDs: trackIDs)
            playbackController.removeTracksFromQueue(trackIDs: Set(trackIDs))
            self?.onLibraryChange?()
        }
    }
}

// MARK: - Helpers

extension MenuHost {
    /// Whether the song has a file on this device, read now.
    func hasLocalFile(_ song: SongRef) -> Bool {
        environment.downloadStore.isDownloaded(trackID: song.trackID)
    }

    /// The song as the queue holds it. A library row brings its file; any
    /// other song is found by ID when it plays, and the player leaves out
    /// a song without a file, so a list plays what it has (UI 7.2).
    func playbackTrack(for song: SongRef) -> PlaybackTrack {
        PlaybackTrack(
            id: song.trackID,
            title: song.title,
            artistName: song.artistName,
            albumName: song.albumTitle,
            albumID: song.albumID,
            artworkURL: environment.paths.cachedArtworkURL(for: song.trackID),
            durationInSeconds: song.durationMillis.map { TimeInterval($0) / 1000 },
            localFileURL: song.relativePath.map { environment.paths.absoluteAudioURL(for: $0) },
        )
    }

    /// A song without a file: a failed download tries again, one under way
    /// opens Downloads, and otherwise the song asks to be downloaded first
    /// (decision 1). Nothing plays when the download finishes. Row taps
    /// and menus ask here only.
    func offerDownload(_ song: SongRef) {
        switch environment.downloadManager.tasks[song.trackID]?.state {
        case .failed:
            retryDownload(trackID: song.trackID)
        case .some:
            navigator.openDownloads()
        case nil:
            askToDownload(song)
        }
    }

    private func askToDownload(_ song: SongRef) {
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
