//
//  MenuFacts.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

/// A kind of fact an action reads. Quick kinds are read when the menu
/// opens; async kinds make the action a pending item the renderer turns
/// into one deferred element.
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
    /// Artist credits for Go to Artist: a library query, so async.
    case credits

    var isAsync: Bool {
        self == .credits
    }

    static let quick: Set<FactKind> = Set(allCases.filter { !$0.isAsync })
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
    /// Artist credits by track ID, main performers first.
    var credits: [String: [ArtistReference]]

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
    }

    /// The songs of the subject, a download task's included.
    func songs(of subject: MenuSubject) -> [SongRef] {
        if case let .download(trackID) = subject {
            return downloadTasks[trackID].map { [$0.song] } ?? []
        }
        return subject.songs
    }

    func isDownloaded(_ song: SongRef) -> Bool {
        downloadedTrackIDs.contains(song.trackID)
    }

    func isLiked(_ song: SongRef) -> Bool {
        likedTrackIDs.contains(song.trackID)
    }

    /// The same facts with what `other` loaded on top.
    func merging(_ other: MenuFacts) -> MenuFacts {
        var merged = self
        merged.loaded.formUnion(other.loaded)
        if other.loaded.contains(.credits) {
            merged.credits.merge(other.credits) { _, new in new }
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
}

/// Reads the facts from the app's stores.
@MainActor
final class LiveMenuFactsSource: MenuFactsSource {
    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    func quickFacts(for request: MenuRequest) -> MenuFacts {
        var facts = MenuFacts()
        if case let .download(trackID) = request.subject,
           let task = environment.downloadManager.tasks[trackID]
        {
            facts.downloadTasks[trackID] = MenuDownloadFact(
                song: SongRef(task),
                state: downloadState(of: task),
            )
        }

        let songs = facts.songs(of: request.subject)
        let trackIDs = Set(songs.map(\.trackID))
        // One query for every song of the subject, never a read per song.
        facts.downloadedTrackIDs = trackIDs.isEmpty
            ? []
            : environment.downloadStore.downloadedTrackIDs(among: Array(trackIDs))
        for song in songs where facts.downloadedTrackIDs.contains(song.trackID) {
            if song.trackID.isCatalogID || song.albumID?.isCatalogID == true {
                facts.repairableTrackIDs.insert(song.trackID)
            }
        }

        let store = environment.playlistStore
        facts.likedTrackIDs = trackIDs.filter { store.isLiked(trackID: $0) }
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

    func queueHolds(_ trackID: String, at index: Int) -> Bool {
        let queue = environment.playbackController.latestSnapshot.queue
        return queue.indices.contains(index) && queue[index].id == trackID
    }

    func facts(_ kinds: Set<FactKind>, for request: MenuRequest) async -> MenuFacts {
        var facts = MenuFacts(loaded: [])
        if kinds.contains(.credits) {
            let resolver = environment.libraryResolver
            let songs = quickSongs(for: request)
            for song in songs {
                facts.credits[song.trackID] = await resolver.artistReferences(
                    forTrackID: song.trackID,
                    fallbackArtistName: song.artistName,
                )
            }
            facts.loaded.insert(.credits)
        }
        return facts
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
