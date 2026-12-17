//
//  MenuFacts.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Combine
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
    /// The bytes Delete from Library frees, read from the files off the
    /// main thread when it is picked, for its alert (`MenuHost.perform`).
    case freedBytes

    /// What the facts read when the menu opens cannot know about this
    /// subject: a song's credits; an album's or an artist's songs, and
    /// with them which are downloaded. A playlist's songs are in memory,
    /// but which are downloaded is one file check per song, so only
    /// Download All waits for it, off the main thread (review-p3 M1).
    static func loadedLater(for subject: MenuSubject) -> Set<FactKind> {
        // Read only when the item that needs it is picked.
        let measured: Set<FactKind> = [.freedBytes]
        return measured.union(songsLoadedLater(for: subject))
    }

    private static func songsLoadedLater(for subject: MenuSubject) -> Set<FactKind> {
        switch subject {
        case .album:
            [.songs, .downloaded, .credits, .serverTracks]
        case .artist, .selection(.albums), .selection(.artists):
            [.songs, .downloaded]
        case .playlist:
            [.downloaded, .serverTracks, .credits]
        case let .page(page) where page.playsItsRows:
            [.songs, .downloaded]
        case .selection(.playlists):
            // Only their count is read when the menu opens; the songs, and
            // which have a file, when an item is picked (review-p4 L7).
            [.songs, .downloaded]
        default:
            [.credits]
        }
    }

    /// What a menu of one song knows when it opens; tests start from it.
    static let quick: Set<FactKind> = Set(allCases).subtracting([.credits, .freedBytes])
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

/// One order a list page offers in Sort By.
nonisolated struct MenuSortOption: Hashable, Sendable {
    var id: String
    var title: String
    var symbol: String
}

/// What a page's "…" reads from the screen when it opens: how many rows,
/// its orders, its Reorder mode, its cover.
nonisolated struct MenuPageFact: Hashable, Sendable {
    var itemCount: Int
    var sortOptions: [MenuSortOption]
    /// The `MenuSortOption.id` in use.
    var sortOptionID: String?
    var isReordering: Bool
    /// The playlist page shows a cover Show Cover can open.
    var hasCover: Bool
    /// The cover is drawn from the songs, so it can be drawn again.
    var canRegenerateCover: Bool

    init(
        itemCount: Int = 0,
        sortOptions: [MenuSortOption] = [],
        sortOptionID: String? = nil,
        isReordering: Bool = false,
        hasCover: Bool = false,
        canRegenerateCover: Bool = false,
    ) {
        self.itemCount = itemCount
        self.sortOptions = sortOptions
        self.sortOptionID = sortOptionID
        self.isReordering = isReordering
        self.hasCover = hasCover
        self.canRegenerateCover = canRegenerateCover
    }
}

/// The download list as the Downloads "…" reads it.
nonisolated struct MenuDownloadsFact: Hashable, Sendable {
    var taskCount: Int
    /// Tasks not failed: what Pause All pauses.
    var activeCount: Int
    var failedCount: Int
    /// Tasks waiting for Wi-Fi while cellular is off for downloads.
    var waitingForCellularCount: Int
    var isPausedAll: Bool
    var concurrentDownloads: Int

    init(
        taskCount: Int = 0,
        activeCount: Int = 0,
        failedCount: Int = 0,
        waitingForCellularCount: Int = 0,
        isPausedAll: Bool = false,
        concurrentDownloads: Int = 1,
    ) {
        self.taskCount = taskCount
        self.activeCount = activeCount
        self.failedCount = failedCount
        self.waitingForCellularCount = waitingForCellularCount
        self.isPausedAll = isPausedAll
        self.concurrentDownloads = concurrentDownloads
    }
}

/// The player, for the menu bar's Controls and Song menus. Read with the
/// quick facts every time: it is one snapshot the player keeps anyway.
nonisolated struct MenuPlayerFact: Hashable, Sendable {
    /// The playing (or paused) song.
    var song: SongRef?
    var isPlaying = false
    var canGoNext = false
    var canGoPrevious = false
    /// More than one song after the current one.
    var canShuffle = false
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
    /// How many songs selected playlists hold, read when their menu
    /// opens; their songs are read when an item is picked.
    var listSongCount = 0
    /// How many songs a playlist holds more than once.
    var duplicateCount: Int
    /// What Download All Songs fetches; nil when the subject has nothing
    /// the server could send (an imported album).
    var serverTracks: MenuServerTracksFact?
    /// The page on screen, for its "…" and Select mode.
    var page: MenuPageFact
    /// The download list, for the Downloads "…".
    var downloads: MenuDownloadsFact
    /// What the files of the songs Delete from Library removes take on
    /// disk (`FactKind.freedBytes`).
    var freedBytes: Int64
    var player = MenuPlayerFact()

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
        page: MenuPageFact = MenuPageFact(),
        downloads: MenuDownloadsFact = MenuDownloadsFact(),
        freedBytes: Int64 = 0,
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
        self.page = page
        self.downloads = downloads
        self.freedBytes = freedBytes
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
        case _ where subject.readsSongsAsFact:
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
            case .freedBytes: merged.freedBytes = other.freedBytes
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
    /// What the songs' files take on disk, read from the files off the main
    /// thread; nil when it cannot be read.
    func fileBytes(of songs: [SongRef]) async -> Int64?
}

extension MenuFactsSource {
    func fileBytes(of _: [SongRef]) async -> Int64? {
        nil
    }
}

/// The screen behind a page's "…" and its Select mode. It tells what it
/// shows and carries out what only it can (its own Select mode, order,
/// Reorder mode and cover); every other action is the host's.
@MainActor
protocol MenuPageHandling: AnyObject {
    /// Read each time the page's "…" or the selection's menu opens.
    var menuPageFact: MenuPageFact { get }
    /// The songs of every row, in order, for Play and Shuffle in the "…"
    /// of Albums, Artists and Songs; read when picked.
    func menuPageSongs() async -> [SongRef]
    func performPageCommand(_ command: MenuPageCommand)
}

/// Reads the facts from the app's stores.
@MainActor
final class LiveMenuFactsSource: MenuFactsSource {
    private let environment: AppEnvironment
    /// The screen, for a page's facts and songs.
    weak var page: MenuPageHandling?

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    func quickFacts(for request: MenuRequest) -> MenuFacts {
        let subject = request.subject
        var facts = MenuFacts(
            loaded: Set(FactKind.allCases)
                .subtracting(FactKind.loadedLater(for: subject))
                .subtracting(request.leavesOut),
        )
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
        } else if case let .selection(.playlists(ids)) = subject {
            facts.listSongCount = ids.compactMap(store.playlist(for:)).reduce(0) { $0 + $1.songs.count }
        } else if subject.readsSongsAsFact, let known = request.knownSongs?() {
            facts.listSongs = known
            facts.loaded.formUnion([.songs, .downloaded])
        }

        // A selection's songs are library rows (or, for playlists, read
        // later): nothing about them is read per song when its menu opens.
        if facts.loaded.contains(.downloaded), subject.selection == nil {
            let songs = facts.songs(of: subject)
            facts.downloadedTrackIDs = downloadedTrackIDs(among: songs)
            for song in songs where facts.downloadedTrackIDs.contains(song.trackID) {
                if song.trackID.isCatalogID || song.albumID?.isCatalogID == true {
                    facts.repairableTrackIDs.insert(song.trackID)
                }
            }
        }
        // Only Like reads them, and Like is for one song (M1).
        if facts.loaded.contains(.liked), !subject.isList, subject.selection == nil {
            let trackIDs = Set(facts.songs(of: subject).map(\.trackID))
            facts.likedTrackIDs = trackIDs.filter { store.isLiked(trackID: $0) }
        }
        if case let .album(album) = subject, album.id.isCatalogID, facts.loaded.contains(.songs) {
            // The album page's songs, known to its "…": what Download All
            // Songs fetches. An imported album has nothing the server could
            // send, so it has no Download All.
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
        let snapshot = environment.playbackController.latestSnapshot
        facts.playerIndex = snapshot.playerIndex
        facts.player = MenuPlayerFact(snapshot)
        if case .page = subject {
            facts.page = page?.menuPageFact ?? MenuPageFact()
        } else if request.surface == .pageButton || subject.selection != nil {
            // The playlist page's Cover and Reorder, Select All.
            facts.page = page?.menuPageFact ?? MenuPageFact()
        }
        if subject == .page(.downloads) {
            facts.downloads = downloadsFact()
        }
        return facts
    }

    func listSongs(for request: MenuRequest) async -> [SongRef] {
        await listSongs(of: request.subject)
    }

    private func downloadsFact() -> MenuDownloadsFact {
        let manager = environment.downloadManager
        let tasks = manager.tasksPublisher.value
        let waitsForCellular = manager.isPausedForNetwork
        return MenuDownloadsFact(
            taskCount: tasks.count,
            activeCount: tasks.count { $0.state != .failed },
            failedCount: tasks.count { $0.state == .failed },
            waitingForCellularCount: waitsForCellular ? tasks.count { $0.state == .waitingForNetwork } : 0,
            isPausedAll: manager.isPausedAll,
            concurrentDownloads: AppPreferences.maxConcurrentDownloads,
        )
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
        if subject.readsSongsAsFact, !kinds.isDisjoint(with: songKinds) {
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

    /// What the songs' files take on disk, read from the files themselves
    /// on a background thread: the library's paths in one query, then one
    /// size per file. A song without a row or a file adds nothing.
    func fileBytes(of songs: [SongRef]) async -> Int64? {
        let trackIDs = Array(Set(songs.map(\.trackID)))
        guard !trackIDs.isEmpty else {
            return 0
        }
        let paths = environment.paths
        do {
            return try await environment.databaseManager.read { manager in
                try manager.relativePaths(forTrackIDs: trackIDs).values.reduce(into: Int64.zero) { total, path in
                    let url = paths.absoluteAudioURL(for: path)
                    if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        total += Int64(size)
                    }
                }
            }
        } catch {
            AppLog.error(self, "fileBytes failed count=\(trackIDs.count): \(error)")
            return nil
        }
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
        case let .selection(.albums(albums)):
            // One read for every album, in the order they were picked.
            do {
                let ids = albums.map(\.id)
                return try await database.read { manager in
                    try ids.flatMap { try manager.tracks(inAlbumID: $0) }
                }.map(SongRef.init)
            } catch {
                AppLog.error(self, "listSongs albums read failed count=\(albums.count) error=\(error)")
                return []
            }
        case let .selection(.artists(artists)):
            // Each artist's songs as its page plays them; a song two of
            // them share comes once.
            do {
                let keys = artists.map(\.key)
                let rows = try await database.read { manager in
                    try keys.flatMap { try manager.artistPlaybackQueue(key: $0) }
                }
                var seen = Set<String>()
                return rows.filter { seen.insert($0.trackID).inserted }.map(SongRef.init)
            } catch {
                AppLog.error(self, "listSongs artists read failed count=\(artists.count) error=\(error)")
                return []
            }
        case let .selection(.playlists(ids)):
            return ids.compactMap(environment.playlistStore.playlist(for:)).flatMap(\.songs).map(SongRef.init)
        case .page:
            return await page?.menuPageSongs() ?? []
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

nonisolated extension MenuPlayerFact {
    /// The same rules as the Now Playing buttons
    /// (`NowPlayingContentMapper`), so a key and a button agree.
    init(_ snapshot: PlaybackSnapshot) {
        let song = snapshot.currentTrack.map(SongRef.init)
        self.init(
            song: song,
            isPlaying: NowPlayingContentMapper.isPlaying(for: snapshot.state),
            canGoNext: NowPlayingContentMapper.isNextAvailable(for: snapshot),
            canGoPrevious: song != nil && NowPlayingContentMapper.isPreviousAvailable(for: snapshot),
            canShuffle: snapshot.upcoming.count > 1,
        )
    }
}
