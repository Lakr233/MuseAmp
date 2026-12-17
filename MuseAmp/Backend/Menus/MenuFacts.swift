//
//  MenuFacts.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

/// A kind of fact an action reads. Most are read when the menu opens;
/// the ones `loadedLater(for:)` names for the subject need the database or
/// the server, so the actions needing them are pending until they arrive.
nonisolated enum FactKind: Hashable, Sendable, CaseIterable {
    /// The subject's songs that have a file on this device: one query for
    /// all of them.
    case downloaded
    /// The subject's downloaded songs whose cover can be fetched again
    /// (server IDs). Read from the songs' own IDs, with `downloaded`.
    case repairable
    case liked
    case playlists
    case network
    /// The current queue position.
    case queue
    case downloadTasks
    /// Artist credits for Go to Artist: a library query.
    case credits
    /// The songs of an album, an artist or a playlist (`listSongs`). A
    /// playlist's are in memory; an album's and an artist's are a library
    /// query, or the server for an album only there.
    case songs
    /// What the server holds of an album, for Download All Songs.
    case serverTracks

    /// What the facts read when the menu opens cannot know about this
    /// subject: a song's credits; an album's or an artist's songs, and
    /// with them which are downloaded. A playlist's songs are in memory,
    /// but which are downloaded is one file check per song, so only
    /// Download All waits for it, off the main thread (review-p3 M1).
    static func loadedLater(for subject: MenuSubject) -> Set<FactKind> {
        switch subject {
        case .album:
            [.songs, .downloaded, .credits, .serverTracks]
        case .artist:
            [.songs, .downloaded]
        case .playlist:
            [.downloaded, .serverTracks, .credits]
        default:
            [.credits]
        }
    }

    /// What a menu of one song knows when it opens; tests start from it.
    static let quick: Set<FactKind> = Set(allCases).subtracting([.credits])
}

/// The songs the server holds of an album or a playlist, and which of them
/// are not on this device: Download All Songs fetches those.
nonisolated struct MenuServerTracksFact: Hashable, Sendable {
    var songs: [SongRef]
    var notDownloaded: [SongRef]

    var isAllDownloaded: Bool {
        notDownloaded.isEmpty
    }
}

nonisolated struct MenuPlaylistFact: Hashable, Sendable {
    var id: UUID
    var name: String
    var isLiked: Bool

    init(id: UUID, name: String, isLiked: Bool = false) {
        self.id = id
        self.name = name
        self.isLiked = isLiked
    }
}

nonisolated struct MenuDownloadFact: Hashable, Sendable {
    nonisolated enum State: Hashable, Sendable {
        case waiting
        /// Waiting for Wi-Fi; Allow Cellular Download applies.
        case waitingForCellular
        case active
        case paused
        case failed
    }

    var song: SongRef
    var state: State
}

/// Everything the availability rules read. The planner never reads
/// anything else, so a test builds one by hand.
nonisolated struct MenuFacts: Hashable, Sendable {
    /// The kinds filled in. An action needing a kind not loaded is planned
    /// as pending.
    var loaded: Set<FactKind>
    var downloadedTrackIDs: Set<String>
    var repairableTrackIDs: Set<String>
    var likedTrackIDs: Set<String>
    /// In the store's order (most recently updated first).
    var playlists: [MenuPlaylistFact]
    var isOffline: Bool
    /// The queue index of the playing song.
    var playerIndex: Int?
    var downloadTasks: [String: MenuDownloadFact]
    /// Artist credits by track ID, main performers first; an album's
    /// owners under `albumCreditsKey(_:)`.
    var credits: [String: [ArtistReference]]
    /// The songs of an album, an artist or a playlist, in play order.
    var listSongs: [SongRef]
    /// How many songs a playlist holds more than once.
    var duplicateCount: Int
    /// What Download All Songs fetches; nil when the subject has nothing
    /// the server could send (an imported album).
    var serverTracks: MenuServerTracksFact?

    init(
        loaded: Set<FactKind> = FactKind.quick,
        downloadedTrackIDs: Set<String> = [],
        repairableTrackIDs: Set<String> = [],
        likedTrackIDs: Set<String> = [],
        playlists: [MenuPlaylistFact] = [],
        isOffline: Bool = false,
        playerIndex: Int? = nil,
        downloadTasks: [String: MenuDownloadFact] = [:],
        credits: [String: [ArtistReference]] = [:],
        listSongs: [SongRef] = [],
        duplicateCount: Int = 0,
        serverTracks: MenuServerTracksFact? = nil,
    ) {
        self.loaded = loaded
        self.downloadedTrackIDs = downloadedTrackIDs
        self.repairableTrackIDs = repairableTrackIDs
        self.likedTrackIDs = likedTrackIDs
        self.playlists = playlists
        self.isOffline = isOffline
        self.playerIndex = playerIndex
        self.downloadTasks = downloadTasks
        self.credits = credits
        self.listSongs = listSongs
        self.duplicateCount = duplicateCount
        self.serverTracks = serverTracks
    }

    /// Where an album's owners sit in `credits`.
    static func albumCreditsKey(_ albumID: String) -> String {
        "album:\(albumID)"
    }

    /// The songs of the subject: a download task's, a list's, or the ones
    /// the subject names.
    func songs(of subject: MenuSubject) -> [SongRef] {
        switch subject {
        case let .download(trackID):
            downloadTasks[trackID].map { [$0.song] } ?? []
        case .album, .artist, .playlist:
            listSongs
        default:
            subject.songs
        }
    }

    /// The artists Go to Artist offers: a song's credits, an album's
    /// owners.
    func artists(of subject: MenuSubject) -> [ArtistReference] {
        if case let .album(album) = subject {
            return credits[Self.albumCreditsKey(album.id)] ?? []
        }
        return songs(of: subject).flatMap { credits[$0.trackID] ?? [] }
    }

    func isDownloaded(_ song: SongRef) -> Bool {
        downloadedTrackIDs.contains(song.trackID)
    }

    func isLiked(_ song: SongRef) -> Bool {
        likedTrackIDs.contains(song.trackID)
    }

    /// The playlist named in the facts.
    func playlist(_ id: UUID) -> MenuPlaylistFact? {
        playlists.first { $0.id == id }
    }

    /// The same facts with what `other` loaded on top. A kind both loaded
    /// keeps these values (read later, so newer); credits add up.
    func merging(_ other: MenuFacts) -> MenuFacts {
        var merged = self
        let added = other.loaded.subtracting(loaded)
        merged.loaded.formUnion(other.loaded)
        if other.loaded.contains(.credits) {
            merged.credits.merge(other.credits) { _, new in new }
        }
        for kind in added {
            switch kind {
            case .downloaded: merged.downloadedTrackIDs = other.downloadedTrackIDs
            case .repairable: merged.repairableTrackIDs = other.repairableTrackIDs
            case .liked: merged.likedTrackIDs = other.likedTrackIDs
            case .playlists: merged.playlists = other.playlists
            case .network: merged.isOffline = other.isOffline
            case .queue: merged.playerIndex = other.playerIndex
            case .downloadTasks: merged.downloadTasks = other.downloadTasks
            case .credits: break
            case .songs:
                merged.listSongs = other.listSongs
                merged.duplicateCount = other.duplicateCount
            case .serverTracks: merged.serverTracks = other.serverTracks
            }
        }
        return merged
    }
}

/// Where facts come from. `MenuHost` asks for the quick ones when a menu
/// opens and for the async ones inside a deferred element.
@MainActor
protocol MenuFactsSource: AnyObject {
    func quickFacts(for request: MenuRequest) -> MenuFacts
    func facts(_ kinds: Set<FactKind>, for request: MenuRequest) async -> MenuFacts
    /// Whether the queue holds `trackID` at `index` now, read when a queue
    /// row's pick runs.
    func queueHolds(_ trackID: String, at index: Int) -> Bool
    /// An album's, an artist's or a playlist's songs alone, with no
    /// download state: a drop adds them (`MenuHost+Drag`).
    func listSongs(for request: MenuRequest) async -> [SongRef]
}

/// Reads the facts from the app's stores.
@MainActor
final class LiveMenuFactsSource: MenuFactsSource {
    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    func quickFacts(for request: MenuRequest) -> MenuFacts {
        let subject = request.subject
        var facts = MenuFacts(loaded: Set(FactKind.allCases).subtracting(FactKind.loadedLater(for: subject)))
        if case let .download(trackID) = subject,
           let task = environment.downloadManager.tasks[trackID]
        {
            facts.downloadTasks[trackID] = MenuDownloadFact(
                song: SongRef(task),
                state: downloadState(of: task),
            )
        }

        let store = environment.playlistStore
        if case let .playlist(id) = subject, let playlist = store.playlist(for: id) {
            // In memory: a playlist's songs are known when its menu opens.
            facts.listSongs = playlist.songs.map(SongRef.init)
            facts.duplicateCount = store.duplicateSongCount(in: id)
        } else if subject.isList, let known = request.knownSongs?() {
            facts.listSongs = known
            facts.loaded.formUnion([.songs, .downloaded])
        }

        if facts.loaded.contains(.downloaded) {
            let songs = facts.songs(of: subject)
            facts.downloadedTrackIDs = downloadedTrackIDs(among: songs)
            for song in songs where facts.downloadedTrackIDs.contains(song.trackID) {
                if song.trackID.isCatalogID || song.albumID?.isCatalogID == true {
                    facts.repairableTrackIDs.insert(song.trackID)
                }
            }
            // Only Like reads them, and Like is for one song (M1).
            if !subject.isList {
                let trackIDs = Set(songs.map(\.trackID))
                facts.likedTrackIDs = trackIDs.filter { store.isLiked(trackID: $0) }
            }
        }
        if case let .album(album) = subject, album.origin == .catalog, facts.loaded.contains(.songs) {
            // The album page's songs are the server's.
            facts.serverTracks = serverTracks(facts.listSongs, downloaded: facts.downloadedTrackIDs)
            facts.loaded.insert(.serverTracks)
        }

        facts.playlists = store.playlists.map { playlist in
            MenuPlaylistFact(
                id: playlist.id,
                name: playlist.name,
                isLiked: playlist.id == Playlist.likedSongsPlaylistID,
            )
        }

        let network = environment.networkMonitor
        facts.isOffline = network.hasReported && network.connectionType == .none
        facts.playerIndex = environment.playbackController.latestSnapshot.playerIndex
        return facts
    }

    func listSongs(for request: MenuRequest) async -> [SongRef] {
        await listSongs(of: request.subject)
    }

    func queueHolds(_ trackID: String, at index: Int) -> Bool {
        let queue = environment.playbackController.latestSnapshot.queue
        return queue.indices.contains(index) && queue[index].id == trackID
    }

    func facts(_ kinds: Set<FactKind>, for request: MenuRequest) async -> MenuFacts {
        let subject = request.subject
        var facts = MenuFacts(loaded: [])
        var songKinds: Set<FactKind> = [.songs, .downloaded]
        if case .playlist = subject {
            // Its Download All is worked out from its songs.
            songKinds.insert(.serverTracks)
        }
        if subject.isList, !kinds.isDisjoint(with: songKinds) {
            let songs = await listSongs(of: subject)
            facts.listSongs = songs
            facts.downloadedTrackIDs = await downloadedTrackIDsOffMain(among: songs)
            facts.loaded.formUnion([.songs, .downloaded])
            switch subject {
            case let .album(album) where album.origin == .catalog:
                facts.serverTracks = serverTracks(songs, downloaded: facts.downloadedTrackIDs)
                facts.loaded.insert(.serverTracks)
            case .playlist:
                // Nothing to fetch without a server (review-p3 M2).
                if environment.apiClient.catalogServerKey != nil {
                    facts.serverTracks = serverTracks(songs, downloaded: facts.downloadedTrackIDs)
                }
                facts.loaded.insert(.serverTracks)
            default:
                break
            }
        }
        if kinds.contains(.serverTracks), !facts.loaded.contains(.serverTracks) {
            if case let .album(album) = subject, let songs = await serverSongs(of: album) {
                facts.serverTracks = await serverTracks(songs, downloaded: downloadedTrackIDsOffMain(among: songs))
            }
            facts.loaded.insert(.serverTracks)
        }
        if kinds.contains(.credits) {
            let resolver = environment.libraryResolver
            if case let .album(album) = subject {
                facts.credits[MenuFacts.albumCreditsKey(album.id)] = await resolver.artistReferences(
                    forAlbumID: album.id,
                    fallbackArtistName: album.artistName,
                )
            } else {
                for song in quickSongs(for: request) {
                    facts.credits[song.trackID] = await resolver.artistReferences(
                        forTrackID: song.trackID,
                        fallbackArtistName: song.artistName,
                    )
                }
            }
            facts.loaded.insert(.credits)
        }
        return facts
    }

    /// One query for every song, never a read per song.
    private func downloadedTrackIDs(among songs: [SongRef]) -> Set<String> {
        let trackIDs = Set(songs.map(\.trackID))
        return trackIDs.isEmpty ? [] : environment.downloadStore.downloadedTrackIDs(among: Array(trackIDs))
    }

    /// The same query and its file checks on a background thread, for the
    /// facts a menu loads later (review-p3 M1).
    private func downloadedTrackIDsOffMain(among songs: [SongRef]) async -> Set<String> {
        let trackIDs = Array(Set(songs.map(\.trackID)))
        guard !trackIDs.isEmpty else {
            return []
        }
        do {
            return try await environment.databaseManager.read { try $0.downloadedTrackIDs(among: trackIDs) }
        } catch {
            AppLog.error(self, "downloadedTrackIDs failed count=\(trackIDs.count): \(error)")
            return []
        }
    }

    private func serverTracks(_ songs: [SongRef], downloaded: Set<String>) -> MenuServerTracksFact {
        MenuServerTracksFact(songs: songs, notDownloaded: songs.filter { !downloaded.contains($0.trackID) })
    }

    /// An album's songs from the library, or from the server for an album
    /// only there; an artist's in the order its page plays them; empty when
    /// the read fails.
    private func listSongs(of subject: MenuSubject) async -> [SongRef] {
        let database = environment.databaseManager
        switch subject {
        case let .album(album) where album.origin == .library:
            do {
                let id = album.id
                return try await database.read { try $0.tracks(inAlbumID: id) }.map(SongRef.init)
            } catch {
                AppLog.error(self, "listSongs album read failed albumID=\(album.id) error=\(error)")
                return []
            }
        case let .album(album):
            return await serverSongs(of: album) ?? []
        case let .artist(artist):
            do {
                let key = artist.key
                return try await database.read { try $0.artistPlaybackQueue(key: key) }.map(SongRef.init)
            } catch {
                AppLog.error(self, "listSongs artist read failed key=\(artist.key) error=\(error)")
                return []
            }
        case let .playlist(id):
            return environment.playlistStore.playlist(for: id)?.songs.map(SongRef.init) ?? []
        default:
            return []
        }
    }

    /// The album as the server has it; nil for an album the server cannot
    /// know (imported files) or when it does not answer.
    private func serverSongs(of album: AlbumRef) async -> [SongRef]? {
        guard album.id.isKnownAlbumID, environment.apiClient.catalogServerKey != nil else {
            return nil
        }
        do {
            let detail = try await environment.apiClient.album(id: album.id)
            return detail?.relationships?.tracks?.data.map {
                SongRef($0, albumID: album.id, albumName: $0.attributes.albumName ?? album.title)
            }
        } catch {
            AppLog.warning(self, "serverSongs failed albumID=\(album.id) error=\(error)")
            return nil
        }
    }

    private func quickSongs(for request: MenuRequest) -> [SongRef] {
        if case let .download(trackID) = request.subject {
            return environment.downloadManager.tasks[trackID].map { [SongRef($0)] } ?? []
        }
        return request.subject.songs
    }

    private func downloadState(of task: ActiveDownloadTask) -> MenuDownloadFact.State {
        switch task.state {
        case .waiting:
            .waiting
        case .waitingForNetwork:
            environment.downloadManager.isPausedForNetwork ? .waitingForCellular : .waiting
        case .resolving, .downloading, .finalizing:
            .active
        case .paused:
            .paused
        case .failed:
            .failed
        }
    }
}
