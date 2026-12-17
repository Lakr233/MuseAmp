//
//  CarPlayLibraryProvider.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

import Foundation
import MuseAmpDatabaseKit

/// Reads the library, playlists and queue for the CarPlay screen in the
/// order the iPhone shows them, and starts playback for CarPlay rows. It
/// owns no state: everything comes from the shared environment.
@MainActor
final class CarPlayLibraryProvider {
    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    private var playbackController: PlaybackController {
        environment.playbackController
    }

    // MARK: - Content

    func albums(limits: CarPlayListLimits) -> CarPlayListContent {
        let lastPlayed = environment.playHistoryStore.albumLastPlayedDates()
        let albums = sortedAlbums(lastPlayed: lastPlayed)
        let recentlyPlayed = albums
            .filter { lastPlayed[$0.albumID] != nil }
            .sorted { (lastPlayed[$0.albumID] ?? .distantPast) > (lastPlayed[$1.albumID] ?? .distantPast) }
        return CarPlayContentBuilder.albums(albums, recentlyPlayed: recentlyPlayed, limits: limits)
    }

    func albumDetail(albumID: String, limits: CarPlayListLimits) -> CarPlayListContent {
        CarPlayContentBuilder.albumDetail(
            album: album(id: albumID),
            albumID: albumID,
            tracks: albumTracks(albumID: albumID),
            limits: limits,
        )
    }

    func songs(limits: CarPlayListLimits) -> CarPlayListContent {
        CarPlayContentBuilder.songs(sortedSongs(), limits: limits)
    }

    func playlists(limits: CarPlayListLimits) -> CarPlayListContent {
        CarPlayContentBuilder.playlists(sortedPlaylists(), limits: limits)
    }

    func playlistDetail(id: UUID, limits: CarPlayListLimits) -> CarPlayListContent {
        guard let playlist = environment.playlistStore.playlist(for: id) else {
            return CarPlayListContent(
                title: String(localized: "Playlist"),
                sections: [],
                emptyTitle: String(localized: "No Songs Yet"),
            )
        }
        return CarPlayContentBuilder.playlistDetail(playlist, limits: limits)
    }

    func upNext(limits: CarPlayListLimits) -> CarPlayListContent {
        let snapshot = playbackController.latestSnapshot
        return CarPlayContentBuilder.upNext(
            queue: snapshot.queue,
            playerIndex: snapshot.playerIndex,
            limits: limits,
        )
    }

    func nowPlaying(limits: CarPlayListLimits) -> CarPlayListContent {
        let snapshot = playbackController.latestSnapshot
        return CarPlayContentBuilder.nowPlaying(
            queue: snapshot.queue,
            playerIndex: snapshot.playerIndex,
            limits: limits,
        )
    }

    /// The album of the playing song when it is in the library.
    var currentAlbumID: String? {
        guard let albumID = playbackController.latestSnapshot.currentTrack?.albumID,
              !albumTracks(albumID: albumID).isEmpty
        else {
            return nil
        }
        return albumID
    }

    // MARK: - Playback

    /// Runs a playback row. Returns whether playback started or moved.
    @discardableResult
    func perform(_ action: CarPlayRowAction) async -> Bool {
        AppLog.info(self, "perform action=\(String(describing: action))")
        switch action {
        case let .playAlbum(albumID, startTrackID, shuffle):
            return await play(
                albumTracks(albumID: albumID).map { $0.playbackTrack(paths: environment.paths) },
                startTrackID: startTrackID,
                source: .album(id: albumID),
                shuffle: shuffle,
            )
        case let .playLibrary(startTrackID, shuffle):
            return await play(
                sortedSongs().map { $0.playbackTrack(paths: environment.paths) },
                startTrackID: startTrackID,
                source: .library,
                shuffle: shuffle,
            )
        case let .playPlaylist(id, startEntryID, shuffle):
            guard let playlist = environment.playlistStore.playlist(for: id) else {
                AppLog.warning(self, "perform playlist missing id=\(id)")
                return false
            }
            let start: Int?
            switch CarPlayContentBuilder.playlistStart(entryID: startEntryID, in: playlist.songs) {
            case .beginning:
                start = nil
            case let .entry(index):
                start = index
            case .removed:
                // Playing a neighbour instead would be a song the driver
                // did not pick. The list refreshes without the row.
                AppLog.warning(self, "perform playlist entry removed id=\(id) entryID=\(startEntryID ?? "nil")")
                return false
            }
            return await play(
                playlist.songs.map(playbackTrack(for:)),
                startIndex: start,
                source: .playlist(id),
                shuffle: shuffle,
            )
        case let .skipToQueueTrack(trackID, previousIndex):
            let snapshot = playbackController.latestSnapshot
            guard let index = CarPlayContentBuilder.queueIndex(
                of: trackID,
                near: previousIndex,
                in: snapshot.queue,
                playerIndex: snapshot.playerIndex,
            ) else {
                AppLog.warning(self, "perform queue song no longer queued trackID=\(trackID)")
                return false
            }
            playbackController.skipToQueueTrack(at: index)
            return true
        case .openAlbum, .openPlaylist, .showNowPlaying:
            return false
        }
    }

    func toggleShuffle() {
        playbackController.setShuffle(!playbackController.latestSnapshot.shuffled)
    }

    /// Off, then the whole queue, then the current song, as on iPhone.
    func cycleRepeatMode() {
        playbackController.cycleRepeatMode()
    }

    private func play(
        _ tracks: [PlaybackTrack],
        startTrackID: String?,
        source: PlaybackSource,
        shuffle: Bool,
    ) async -> Bool {
        let startIndex = startTrackID.flatMap { id in tracks.firstIndex { $0.id == id } }
        return await play(tracks, startIndex: startIndex, source: source, shuffle: shuffle)
    }

    private func play(
        _ tracks: [PlaybackTrack],
        startIndex: Int?,
        source: PlaybackSource,
        shuffle: Bool,
    ) async -> Bool {
        guard !tracks.isEmpty else {
            AppLog.warning(self, "play ignored for empty track list source=\(String(describing: source))")
            return false
        }
        // Without a chosen track the queue starts at its first playable song;
        // passing index 0 instead would fail when that song is not downloaded.
        return await playbackController.play(
            tracks: tracks,
            startAt: startIndex,
            source: source,
            shuffle: shuffle,
        )
    }

    // MARK: - Library Reads

    private func readLibrary<T>(_ label: String, fallback: T, _ body: () throws -> T) -> T {
        do {
            return try body()
        } catch {
            AppLog.error(self, "\(label) failed error=\(error)")
            return fallback
        }
    }

    /// The kit's browse queries, in the order the iPhone lists use.
    private func sortedAlbums(lastPlayed: [String: Date]) -> [AlbumGroup] {
        readLibrary("sortedAlbums", fallback: []) {
            try LibrarySortOrder.loadAlbums(
                from: environment.databaseManager,
                by: LibrarySortOrder.storedAlbumSortOption,
                albumLastPlayedDates: lastPlayed,
            ).rows
        }
    }

    private func sortedSongs() -> [LibrarySongRow] {
        let option = LibrarySortOrder.storedSongSortOption
        let lastPlayed = option == .recentlyPlayed ? environment.playHistoryStore.trackLastPlayedDates() : [:]
        return readLibrary("sortedSongs", fallback: []) {
            try LibrarySortOrder.loadSongs(
                from: environment.databaseManager,
                by: option,
                trackLastPlayedDates: lastPlayed,
            ).rows
        }
    }

    private func sortedPlaylists() -> [Playlist] {
        LibrarySortOrder.sortedPlaylists(
            environment.playlistStore.playlists,
            by: LibrarySortOrder.storedPlaylistSortOption,
        )
    }

    private func album(id: String) -> AlbumGroup? {
        readLibrary("album lookup albumID=\(id)", fallback: nil) {
            try environment.databaseManager.album(albumID: id)
        }
    }

    private func albumTracks(albumID: String) -> [AudioTrackRecord] {
        readLibrary("albumTracks albumID=\(albumID)", fallback: []) {
            try environment.databaseManager.tracks(inAlbumID: albumID)
        }
    }

    /// The library copy of a playlist song when there is one, as on iPhone.
    private func playbackTrack(for entry: PlaylistEntry) -> PlaybackTrack {
        if let localTrack = environment.libraryDatabase.trackOrNil(byID: entry.trackID) {
            return localTrack.playbackTrack(paths: environment.paths)
        }
        return entry.playbackTrack(apiClient: environment.apiClient)
    }
}
