//
//  MenuHost+Lists.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import MuseAmpDatabaseKit
import UIKit

// The verbs of album, artist and playlist menus. Like the song verbs, each
// one re-reads what it changes: the subject is the value captured when the
// menu opened, and a playlist deleted meanwhile does nothing.

extension MenuHost {
    // MARK: Play

    func playList(_ songs: [SongRef], mode: MenuListPlayMode, subject: MenuSubject) async {
        let tracks = playableTracks(for: songs)
        guard !tracks.isEmpty else {
            // Nothing downloaded: ask to download the list (decision 1). An
            // artist has no Download All, and its play items hide then; a
            // library page or selection holds only songs with files.
            if songs.isEmpty || !subject.downloadsAllBeforePlaying {
                PlaybackFeedbackPresenter.presentFailure(title: Self.title(of: mode))
            } else {
                askToDownloadAll(songs, subject: subject)
            }
            return
        }
        let controller = environment.playbackController
        switch mode {
        case .play, .shuffle:
            let shuffle = mode == .shuffle
            if await controller.play(tracks: tracks, source: playbackSource(of: subject), shuffle: shuffle) {
                PlaybackFeedbackPresenter.presentPlaySuccess(tracks: tracks, startIndex: shuffle ? nil : 0, shuffle: shuffle)
            } else {
                PlaybackFeedbackPresenter.presentFailure(title: Self.title(of: mode))
            }
        case .next:
            let result = await controller.playNext(tracks)
            PlaybackFeedbackPresenter.presentPlayNextResult(result, tracks: tracks)
        case .queue:
            let count = await controller.addToQueue(tracks)
            PlaybackFeedbackPresenter.presentAddToQueueSuccess(count: count, tracks: tracks)
        }
    }

    /// The songs of the library among these, in order, each with its file.
    /// An album's or an artist's rows carry their file; a playlist's are
    /// looked up in one query (review-p3 M1). Songs not downloaded are left
    /// out, so a list plays what it has.
    func playableTracks(for songs: [SongRef]) -> [PlaybackTrack] {
        let missing = songs.filter { $0.relativePath == nil }.map(\.trackID)
        var relativePaths: [String: String] = [:]
        if !missing.isEmpty {
            do {
                relativePaths = try environment.libraryDatabase.relativePaths(forTrackIDs: missing)
            } catch {
                AppLog.error(self, "playableTracks failed count=\(missing.count): \(error)")
            }
        }
        return songs.compactMap { song in
            guard let path = song.relativePath ?? relativePaths[song.trackID] else {
                return nil
            }
            var song = song
            song.relativePath = path
            return playbackTrack(for: song)
        }
    }

    /// The queue remembers the album, the playlist or the artist.
    private func playbackSource(of subject: MenuSubject) -> PlaybackSource {
        switch subject {
        case let .album(album): .album(id: album.id)
        case let .playlist(id): .playlist(id)
        case let .artist(artist): .adHoc(name: artist.menuName)
        default: playbackSource
        }
    }

    private static func title(of mode: MenuListPlayMode) -> String {
        switch mode {
        case .play: String(localized: "Play")
        case .shuffle: String(localized: "Shuffle")
        case .next: String(localized: "Play Next")
        case .queue: String(localized: "Add to Queue")
        }
    }

    /// A list with no song on this device asks to download them all, as
    /// the album page does. Nothing plays when they arrive.
    func askToDownloadAll(_ songs: [SongRef], subject: MenuSubject) {
        guard let viewController else {
            return
        }
        let album = subject.albumRef
        ConfirmationAlertPresenter.present(
            on: viewController,
            title: String(localized: "Download All Songs"),
            message: album == nil
                ? String(localized: "Download all songs before playing this playlist.")
                : String(localized: "Download all songs before playing this album."),
            confirmTitle: String(localized: "Download All"),
        ) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.downloadAll(songs, album: album)
            }
        }
    }

    // MARK: Library

    func saveAsPlaylist(_ songs: [SongRef], name: String) {
        guard !songs.isEmpty else {
            PlaylistFeedbackPresenter.presentFailure()
            return
        }
        // One write for the playlist and all its songs.
        let playlist = environment.playlistStore.createPlaylist(name: name, songs: songs.map(\.playlistEntry))
        PlaylistFeedbackPresenter.presentAdded(songs, to: playlist.name)
    }

    /// An album's songs come from the server's album, whose tracks carry
    /// their covers. The rest (a playlist's rows, or songs the album did
    /// not list) go as a song's Download does: the cover is signed from the
    /// song's cover art ID, or the server is asked for the song when the
    /// row lacks its album or cover (H1). Those lookups run a few at a
    /// time, and a toast says they are under way (review-p3 M2).
    func downloadAll(_ songs: [SongRef], album: AlbumRef?) async {
        guard !songs.isEmpty else {
            return
        }
        let apiClient = environment.apiClient
        var requests: [SongDownloadRequest] = []
        var leftover = songs
        if let album, album.id.isKnownAlbumID,
           let tracks = try? await apiClient.album(id: album.id)?.relationships?.tracks?.data
        {
            let wanted = Set(songs.map(\.trackID))
            requests = tracks.filter { wanted.contains($0.id) }
                .map { $0.downloadRequest(albumID: album.id, apiClient: apiClient) }
            // A song the album no longer lists still goes on its own (L4).
            let found = Set(requests.map(\.trackID))
            leftover = songs.filter { !found.contains($0.trackID) }
        }
        if !leftover.isEmpty {
            if leftover.count > Self.downloadLookupWidth {
                DownloadSubmissionFeedbackPresenter.presentPreparing()
            }
            requests += await downloadRequests(for: leftover)
        }
        guard !requests.isEmpty else {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Download All Songs"))
            return
        }
        DownloadSubmissionFeedbackPresenter.present(environment.downloadManager.submitRequests(requests))
    }

    /// The album page's own tracks: the server's songs with their covers,
    /// so nothing is looked up (review-p4 L2). Its header Download and a
    /// row's download button come here.
    func download(_ tracks: [CatalogSong], albumID: String) {
        guard !tracks.isEmpty else {
            return
        }
        let apiClient = environment.apiClient
        let requests = tracks.map { $0.downloadRequest(albumID: albumID, apiClient: apiClient) }
        DownloadSubmissionFeedbackPresenter.present(environment.downloadManager.submitRequests(requests))
    }

    /// How many songs `downloadRequests(for:)` looks up at once.
    static let downloadLookupWidth = 6

    /// Each song's request, in the songs' order, looking up at most
    /// `downloadLookupWidth` songs on the server at once.
    func downloadRequests(for songs: [SongRef]) async -> [SongDownloadRequest] {
        var requests: [SongDownloadRequest] = []
        var start = songs.startIndex
        while start < songs.endIndex {
            let end = min(start + Self.downloadLookupWidth, songs.endIndex)
            let lookups = songs[start ..< end].map { song in
                Task { @MainActor in
                    await self.downloadRequest(for: song)
                }
            }
            for (song, lookup) in zip(songs[start ..< end], lookups) {
                guard let request = await lookup.value else {
                    AppLog.warning(self, "downloadAll skipped a song without album trackID=\(song.trackID)")
                    continue
                }
                requests.append(request)
            }
            start = end
        }
        return requests
    }

    // MARK: Playlist

    func sharePlaylist(_ id: UUID) {
        guard let playlist = environment.playlistStore.playlist(for: id) else {
            AppLog.warning(self, "sharePlaylist skipped: playlist gone id=\(id.uuidString)")
            return
        }
        let anchor = shareAnchor?(.playlist(id))
        playlistTransfer.share(
            playlist: playlist,
            barButtonItem: anchor == nil ? barButtonAnchor : nil,
            sourceView: anchor,
            sourceRect: anchor?.bounds,
        )
    }

    /// The alert shows on top of whatever is presented (B14).
    func renamePlaylist(_ id: UUID) {
        let store = environment.playlistStore
        guard let viewController, let playlist = store.playlist(for: id) else {
            return
        }
        TextInputAlertPresenter.present(
            on: viewController,
            title: String(localized: "Rename Playlist"),
            message: String(localized: "Enter a new name for this playlist."),
            placeholder: String(localized: "Playlist Name"),
            text: playlist.name,
        ) { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, store.playlist(for: id) != nil else {
                return
            }
            store.renamePlaylist(id: id, name: trimmed)
        }
    }

    func duplicatePlaylist(_ id: UUID) {
        if environment.playlistStore.duplicatePlaylist(id: id) == nil {
            AppLog.warning(self, "duplicatePlaylist failed id=\(id.uuidString)")
        }
    }

    func removeDuplicates(in id: UUID) {
        environment.playlistStore.removeDuplicateSongs(in: id)
    }

    func clearPlaylist(_ id: UUID) {
        environment.playlistStore.clearSongs(in: id)
    }

    /// A page showing the playlist leaves by itself on `playlistsDidChange`,
    /// and the sidebar selects Albums.
    func deletePlaylist(_ id: UUID) {
        guard id != Playlist.likedSongsPlaylistID else {
            return
        }
        environment.playlistStore.deletePlaylist(id: id)
    }
}
