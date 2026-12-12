//
//  CarPlayLibraryProvider.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

import Foundation
import MuseAmpDatabaseKit
import MuseAmpPlayerKit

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

    /// The iPhone shows Search only while a Subsonic server is configured.
    var isSearchAvailable: Bool {
        AppPreferences.currentSubsonicConfiguration != nil
    }

    // MARK: - Content

    func albums(limits: CarPlayListLimits) -> CarPlayListContent {
        let albums = sortedAlbums()
        let lastPlayed = environment.playHistoryStore.albumLastPlayedDates()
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
        CarPlayContentBuilder.songs(sortedTracks(), limits: limits)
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
            libraryAlbumID: currentAlbumID,
            limits: limits,
        )
    }

    func searchResults(query: String, maximumCount: Int) -> [CarPlayRow] {
        let tracks: [AudioTrackRecord]
        do {
            tracks = try environment.libraryDatabase.searchTracks(query: query)
        } catch {
            AppLog.error(self, "searchResults track search failed error=\(error)")
            tracks = []
        }
        return CarPlayContentBuilder.searchResults(
            query: query,
            albums: sortedAlbums(),
            playlists: sortedPlaylists(),
            matchingTracks: tracks,
            maximumCount: maximumCount,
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

    func playlist(id: UUID) -> Playlist? {
        environment.playlistStore.playlist(for: id)
    }

    // MARK: - Playback

    /// Runs a playback row. Returns whether playback started or moved.
    @discardableResult
    func perform(_ action: CarPlayRowAction) async -> Bool {
        AppLog.info(self, "perform action=\(String(describing: action))")
        switch action {
        case let .playAlbum(albumID, startTrackID, shuffle):
            let tracks = albumTracks(albumID: albumID).map { $0.playbackTrack(paths: environment.paths) }
            return await play(tracks, startTrackID: startTrackID, source: .album(id: albumID), shuffle: shuffle)
        case let .playLibrary(startTrackID, shuffle):
            let tracks = sortedTracks().map { $0.playbackTrack(paths: environment.paths) }
            return await play(tracks, startTrackID: startTrackID, source: .library, shuffle: shuffle)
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
            let tracks = playlist.songs.map(playbackTrack(for:))
            guard !tracks.isEmpty else { return false }
            return await playbackController.play(
                tracks: tracks,
                startAt: shuffle ? start : (start ?? 0),
                source: .playlist(id),
                shuffle: shuffle,
            )
        case let .playTracks(trackIDs, startTrackID):
            let tracks = trackIDs
                .compactMap { environment.libraryDatabase.trackOrNil(byID: $0) }
                .map { $0.playbackTrack(paths: environment.paths) }
            return await play(tracks, startTrackID: startTrackID, source: .library, shuffle: false)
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
        let nextMode: RepeatMode = switch playbackController.latestSnapshot.repeatMode {
        case .off:
            .queue
        case .queue:
            .track
        case .track:
            .off
        }
        playbackController.setRepeatMode(nextMode)
    }

    private func play(
        _ tracks: [PlaybackTrack],
        startTrackID: String?,
        source: PlaybackSource,
        shuffle: Bool,
    ) async -> Bool {
        guard !tracks.isEmpty else {
            AppLog.warning(self, "play ignored for empty track list source=\(String(describing: source))")
            return false
        }
        let startIndex = startTrackID.flatMap { id in tracks.firstIndex { $0.id == id } }
        return await playbackController.play(
            tracks: tracks,
            startAt: shuffle ? startIndex : (startIndex ?? 0),
            source: source,
            shuffle: shuffle,
        )
    }

    // MARK: - Library Reads

    private func sortedAlbums() -> [AlbumGroup] {
        let albums: [AlbumGroup]
        do {
            albums = try environment.libraryDatabase.allAlbums()
        } catch {
            AppLog.error(self, "sortedAlbums failed error=\(error)")
            return []
        }
        return LibrarySortOrder.sortedAlbums(
            albums,
            by: LibrarySortOrder.storedAlbumSortOption,
            albumLastPlayedDates: environment.playHistoryStore.albumLastPlayedDates(),
        )
    }

    private func sortedTracks() -> [AudioTrackRecord] {
        let tracks: [AudioTrackRecord]
        do {
            tracks = try environment.libraryDatabase.allTracks()
        } catch {
            AppLog.error(self, "sortedTracks failed error=\(error)")
            return []
        }
        return LibrarySortOrder.sortedTracks(
            tracks,
            by: LibrarySortOrder.storedSongSortOption,
            trackLastPlayedDates: environment.playHistoryStore.trackLastPlayedDates(),
        )
    }

    private func sortedPlaylists() -> [Playlist] {
        LibrarySortOrder.sortedPlaylists(
            environment.playlistStore.playlists,
            by: LibrarySortOrder.storedPlaylistSortOption,
        )
    }

    private func album(id: String) -> AlbumGroup? {
        do {
            return try environment.libraryDatabase.allAlbums().first { $0.albumID == id }
        } catch {
            AppLog.error(self, "album lookup failed albumID=\(id) error=\(error)")
            return nil
        }
    }

    private func albumTracks(albumID: String) -> [AudioTrackRecord] {
        do {
            return try environment.databaseManager.tracks(inAlbumID: albumID)
        } catch {
            AppLog.error(self, "albumTracks failed albumID=\(albumID) error=\(error)")
            return []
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
