//
//  IntentPlaybackActions.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

/// What the playback App Intents do. They read the library and start
/// playback exactly as CarPlay rows and the library menus do (the same
/// queries, `PlaybackTrack` builders, sources and `PlaybackController`
/// calls), so the queue, play history and Now Playing behave the same.
/// Only songs with a file on this device play; the controller skips the
/// rest.
@MainActor
struct IntentPlaybackActions {
    let playbackController: PlaybackController
    let apiClient: APIClient

    init(playbackController: PlaybackController, apiClient: APIClient) {
        self.playbackController = playbackController
        self.apiClient = apiClient
    }

    init(environment: AppEnvironment) {
        self.init(playbackController: environment.playbackController, apiClient: environment.apiClient)
    }

    /// The shared environment once the saved queue is restored, so the
    /// restore never replaces a queue an intent starts, and the current
    /// song is the one Now Playing shows.
    static func load() async throws -> IntentPlaybackActions {
        try await IntentPlaybackActions(environment: AppDelegate.environmentLoader.loadRestoringPlayback())
    }

    private var databaseManager: DatabaseManager {
        playbackController.database.databaseManager
    }

    private var playlistStore: PlaylistStore {
        playbackController.playlistStore
    }

    private var paths: LibraryPaths {
        playbackController.paths
    }

    /// The song Now Playing shows, nil with an empty queue.
    var currentTrack: PlaybackTrack? {
        playbackController.latestSnapshot.currentTrack
    }

    // MARK: - Library

    /// Plays a playlist from the top, like its CarPlay row.
    @discardableResult
    func playPlaylist(id: UUID, shuffle: Bool) async throws -> Playlist {
        guard let playlist = playlistStore.playlist(for: id) else {
            throw IntentFailure.playlistNotFound
        }
        guard !playlist.songs.isEmpty else {
            throw IntentFailure.emptyPlaylist
        }
        try await play(playlist.songs.map(playbackTrack(for:)), source: .playlist(id), shuffle: shuffle)
        return playlist
    }

    /// Every song in the library, like Shuffle on the Songs list.
    func shuffleLibrary() async throws {
        let rows = try await databaseManager.read { try $0.songs(order: .title).rows }
        guard !rows.isEmpty else {
            throw IntentFailure.emptyLibrary
        }
        let paths = paths
        try await play(rows.map { $0.playbackTrack(paths: paths) }, source: .library, shuffle: true)
    }

    /// An album in track order, like its CarPlay row.
    func playAlbum(id: String, shuffle: Bool) async throws {
        let records = try await databaseManager.read { try $0.tracks(inAlbumID: id) }
        guard !records.isEmpty else {
            throw IntentFailure.albumNotFound
        }
        let paths = paths
        try await play(records.map { $0.playbackTrack(paths: paths) }, source: .album(id: id), shuffle: shuffle)
    }

    /// What Play and Shuffle on an artist play (page, search, menu).
    func playArtist(key: String, name: String, shuffle: Bool) async throws {
        guard !key.isEmpty else {
            throw IntentFailure.artistNotFound
        }
        let rows = try await databaseManager.read { try $0.artistPlaybackQueue(key: key) }
        guard !rows.isEmpty else {
            throw IntentFailure.artistNotFound
        }
        let paths = paths
        try await play(rows.map { $0.playbackTrack(paths: paths) }, source: .adHoc(name: name), shuffle: shuffle)
    }

    /// A song, then the rest of its album, like tapping it on the album
    /// page.
    func playSong(id: String) async throws {
        let (song, album) = try await databaseManager.read { manager -> (AudioTrackRecord?, [AudioTrackRecord]) in
            guard let song = try manager.tracks(byIDs: [id])[id] else {
                return (nil, [])
            }
            return try (song, manager.tracks(inAlbumID: song.albumID))
        }
        guard let song else {
            throw IntentFailure.songNotFound
        }
        let paths = paths
        let started = await playbackController.play(
            track: song.playbackTrack(paths: paths),
            in: album.map { $0.playbackTrack(paths: paths) },
            source: .album(id: song.albumID),
        )
        guard started else {
            AppLog.warning("IntentPlaybackActions", "playSong found the song not playable trackID=\(id)")
            throw IntentFailure.notDownloaded
        }
    }

    // MARK: - Controls

    func togglePlayPause() throws {
        try requireQueue()
        playbackController.togglePlayPause()
    }

    func resume() throws {
        try requireQueue()
        playbackController.play()
    }

    /// Pausing with nothing queued is already done.
    func pause() {
        playbackController.pause()
    }

    func next() throws {
        try requireQueue()
        playbackController.next()
    }

    func previous() throws {
        try requireQueue()
        playbackController.previous()
    }

    // MARK: - Current Song

    /// What liking the current song did.
    enum LikeOutcome: Equatable {
        case liked(title: String)
        /// Already in Liked Songs: nothing changed.
        case alreadyLiked(title: String)
    }

    /// Puts the current song in Liked Songs. Only ever likes: unlike the
    /// heart button it never takes a liked song out.
    func likeCurrentSong() throws -> LikeOutcome {
        guard let track = currentTrack else {
            throw IntentFailure.nothingPlaying
        }
        if playbackController.isLiked(trackID: track.id) {
            return .alreadyLiked(title: track.title)
        }
        // Not liked a moment ago on this actor, so toggling likes it.
        guard playbackController.toggleLiked(track) == .liked else {
            throw IntentFailure.likedSongsUnavailable
        }
        return .liked(title: track.title)
    }

    /// What adding the current song to a playlist did.
    enum AddOutcome: Equatable {
        case added(song: String, playlist: String)
        /// Liked Songs was picked and the song is liked now, or already was.
        case liked(LikeOutcome)
    }

    /// Appends the current song to a playlist, like Add to Playlist in Now
    /// Playing: a song already there is added again. Liked Songs likes the
    /// song instead, since a second copy there would keep it liked after
    /// unliking it.
    func addCurrentSong(toPlaylist id: UUID) throws -> AddOutcome {
        guard let track = currentTrack else {
            throw IntentFailure.nothingPlaying
        }
        if id == Playlist.likedSongsPlaylistID {
            return try .liked(likeCurrentSong())
        }
        guard let playlist = playlistStore.playlist(for: id) else {
            throw IntentFailure.playlistNotFound
        }
        guard playlistStore.addSongs([track.playlistEntry], to: id) else {
            throw IntentFailure.songNotAdded
        }
        return .added(song: track.title, playlist: playlist.name)
    }

    // MARK: - Helpers

    private func requireQueue() throws {
        guard currentTrack != nil else {
            throw IntentFailure.nothingPlaying
        }
    }

    /// Without a chosen song the queue starts at its first playable one,
    /// as CarPlay does: index 0 would fail when that song is not
    /// downloaded.
    private func play(_ tracks: [PlaybackTrack], source: PlaybackSource, shuffle: Bool) async throws {
        let started = await playbackController.play(tracks: tracks, startAt: nil, source: source, shuffle: shuffle)
        guard started else {
            AppLog.warning("IntentPlaybackActions", "play found nothing playable source=\(String(describing: source))")
            throw IntentFailure.notDownloaded
        }
    }

    /// The library copy of a playlist song when there is one, as on iPhone
    /// and CarPlay.
    private func playbackTrack(for entry: PlaylistEntry) -> PlaybackTrack {
        if let localTrack = playbackController.database.trackOrNil(byID: entry.trackID) {
            return localTrack.playbackTrack(paths: paths)
        }
        return entry.playbackTrack(apiClient: apiClient)
    }
}
