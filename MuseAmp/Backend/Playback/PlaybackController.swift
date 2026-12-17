//
//  PlaybackController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AVFoundation
import Combine
import Foundation
import MuseAmpDatabaseKit
import MuseAmpPlayerKit

enum PlayNextResult {
    case played(Int)
    case queued(Int)
    case resumed
    case alreadyPlaying
    case alreadyQueued
    case failed
}

/// An interface that shows playback state, such as the app window or the
/// CarPlay screen.
nonisolated enum PlaybackInterface: Hashable {
    case appWindow
    case carPlay
}

@MainActor
final class PlaybackController {
    nonisolated struct QueueState {
        var currentSource: PlaybackSource?
        var trackLookup: [String: PlaybackTrack] = [:]
        var itemCache: [String: PlayerItem] = [:]

        mutating func reset() {
            currentSource = nil
            trackLookup.removeAll()
        }
    }

    static let periodicPlaybackStatusLogInterval: TimeInterval = 15
    nonisolated static let queueItemIDPrefix = "queue-item"
    private static let adHocQueueSourceName = "Queue"

    @Published var snapshot = PlaybackSnapshot.empty
    var latestSnapshot = PlaybackSnapshot.empty
    /// The position every interface shows. It replays the latest value to a
    /// new subscriber and changes with each time update from the player and
    /// with each published snapshot: the player sends no time updates while
    /// it is paused, so a position that only reached the snapshot would
    /// otherwise stay invisible until playback resumes.
    let playbackTimeSubject = CurrentValueSubject<(currentTime: TimeInterval, duration: TimeInterval), Never>((0, 0))

    let database: MusicLibraryDatabase
    let metadataReader: EmbeddedMetadataReader
    let paths: LibraryPaths
    let playlistStore: PlaylistStore
    let player: MuseAmpPlayerKit.MusicPlayer
    let sessionStore: PlaybackSessionStore
    let playHistoryStore: PlayHistoryStore?

    var queueState = QueueState()
    var didAttemptPersistedRestore = false
    /// The target of the seek in progress, nil once it has landed. Until
    /// then the player still reports the old position, so snapshots use the
    /// target and time updates are dropped.
    var pendingSeekSnapshotTime: TimeInterval?
    var playHistoryTracker = PlayHistoryTracker()
    nonisolated(unsafe) var playlistsDidChangeObserver: NSObjectProtocol?
    nonisolated(unsafe) var playbackStatusLogTimer: Timer?
    nonisolated(unsafe) var routeChangeObserver: NSObjectProtocol?
    private var cancellables: Set<AnyCancellable> = []
    private var pendingLibraryDeletions: Set<String> = []
    /// Interfaces currently showing playback. Snapshots and time updates
    /// are published only while at least one of them is visible. It starts
    /// empty because the process can launch for CarPlay alone, with no app
    /// window. Each interface adds itself once it is on screen.
    var visibleInterfaces: Set<PlaybackInterface> = []
    var isUIPublishingSuspended: Bool {
        visibleInterfaces.isEmpty
    }

    /// Opens Now Playing the way a tap on the mini player does. The app's
    /// root registers it once; a tap on the current song in a list uses it.
    var presentNowPlaying: (@MainActor () -> Void)?

    init(
        apiClient _: APIClient? = nil,
        database: MusicLibraryDatabase,
        downloadStore _: DownloadStore? = nil,
        metadataReader: EmbeddedMetadataReader,
        paths: LibraryPaths,
        playlistStore: PlaylistStore,
        player: MuseAmpPlayerKit.MusicPlayer? = nil,
        sessionStore: PlaybackSessionStore? = nil,
        playHistoryStore: PlayHistoryStore? = nil,
    ) {
        let resolvedPlayer = player ?? MuseAmpPlayerKit.MusicPlayer(logger: Self.playerLogger)
        self.database = database
        self.metadataReader = metadataReader
        self.paths = paths
        self.playlistStore = playlistStore
        self.player = resolvedPlayer
        self.sessionStore = sessionStore ?? PlaybackSessionStore(fileURL: paths.playbackStateURL)
        self.playHistoryStore = playHistoryStore
        resolvedPlayer.delegate = self
        resolvedPlayer.setPeriodicTimeObserverSuspended(isUIPublishingSuspended)
        resolvedPlayer.configureLikeCommand(
            title: String(localized: "Like"),
            shortTitle: String(localized: "Like"),
        ) { [weak self] in
            guard let self else {
                return false
            }
            return toggleLikedCurrentTrack() != .playlistUnavailable
        }
        playlistsDidChangeObserver = NotificationCenter.default.addObserver(
            forName: .playlistsDidChange,
            object: playlistStore,
            queue: .main,
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSnapshot(persistState: true)
            }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main,
        ) { [weak self] notification in
            let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Task { @MainActor [weak self] in
                self?.handleRouteChange(reason: reason)
            }
        }
        // Deleting a song from the library deletes its file, so a queue row
        // left behind plays another song. Every way of deleting reaches the
        // queue here, including screens that never call this controller.
        database.databaseManager.events
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard case let .tracksChanged(_, _, deleted) = event, !deleted.isEmpty else { return }
                self?.removeDeletedTracksFromQueue(deleted)
            }
            .store(in: &cancellables)
        refreshSnapshot()
    }

    // MARK: - Playback Control

    @discardableResult
    func play(
        tracks: [PlaybackTrack],
        startAt startIndex: Int? = nil,
        source: PlaybackSource,
        shuffle: Bool = false,
    ) async -> Bool {
        guard !tracks.isEmpty else {
            AppLog.warning(self, "play ignored for empty track list")
            return false
        }

        let resolvedItems = resolvePlayableItems(for: tracks)
        guard !resolvedItems.isEmpty else {
            AppLog.warning(self, "play found no playable items source=\(String(describing: source))")
            return false
        }

        // nil start = no user-chosen track: shuffle must randomize the first
        // song too, so the player must not receive a pinned index.
        var preferredStart: Int?
        if let startIndex {
            // A chosen track that cannot play must not start another song.
            guard let playableStart = preferredStartIndex(for: resolvedItems, requestedIndex: startIndex) else {
                let trackID = tracks.indices.contains(startIndex) ? tracks[startIndex].id : "nil"
                AppLog.warning(self, "play ignored because the chosen track is not playable index=\(startIndex) trackID=\(trackID)")
                return false
            }
            preferredStart = playableStart
        }

        let orderedItems = resolvedItems.map(\.item)

        queueState.currentSource = source
        queueState.trackLookup = Dictionary(uniqueKeysWithValues: resolvedItems.map { ($0.item.id, $0.track) })
        player.startPlayback(items: orderedItems, startIndex: preferredStart, shuffle: shuffle)
        return true
    }

    @discardableResult
    func play(
        track: PlaybackTrack,
        in tracks: [PlaybackTrack],
        source: PlaybackSource,
        shuffle: Bool = false,
    ) async -> Bool {
        // A track missing from the list plays on its own, never the list's first song.
        guard let startIndex = tracks.firstIndex(where: { $0.id == track.id }) else {
            return await play(tracks: [track], startAt: 0, source: source, shuffle: shuffle)
        }
        return await play(tracks: tracks, startAt: startIndex, source: source, shuffle: shuffle)
    }

    @discardableResult
    func playNext(_ tracks: [PlaybackTrack]) async -> PlayNextResult {
        guard !tracks.isEmpty else { return .failed }
        if player.queue.totalCount == 0 {
            let started = await play(tracks: tracks, source: .adHoc(name: Self.adHocQueueSourceName))
            return started ? .played(tracks.count) : .failed
        }

        if tracks.count == 1, let track = tracks.first {
            if track.id == latestSnapshot.currentTrack?.id {
                if latestSnapshot.state == .paused {
                    AppLog.info(self, "playNext: resuming paused track trackID=\(track.id)")
                    player.play()
                    return .resumed
                }
                AppLog.info(self, "playNext: track is currently playing, no-op trackID=\(track.id)")
                return .alreadyPlaying
            }
            if let nextTrack = latestSnapshot.upcoming.first, nextTrack.id == track.id {
                AppLog.info(self, "playNext: track is already next, no-op trackID=\(track.id)")
                return .alreadyQueued
            }
        }

        let resolvedItems = resolvePlayableItems(for: tracks)
        guard !resolvedItems.isEmpty else { return .failed }
        registerTracks(for: resolvedItems)
        player.playNext(resolvedItems.map(\.item))
        refreshSnapshot(persistState: true)
        return .queued(resolvedItems.count)
    }

    @discardableResult
    func addToQueue(_ tracks: [PlaybackTrack]) async -> Int {
        guard !tracks.isEmpty else { return 0 }
        if player.queue.totalCount == 0 {
            let started = await play(tracks: tracks, source: .adHoc(name: Self.adHocQueueSourceName))
            return started ? tracks.count : 0
        }

        let resolvedItems = resolvePlayableItems(for: tracks)
        guard !resolvedItems.isEmpty else { return 0 }
        registerTracks(for: resolvedItems)
        player.addToQueue(resolvedItems.map(\.item))
        refreshSnapshot(persistState: true)
        return resolvedItems.count
    }

    func togglePlayPause() {
        AppLog.info(self, "togglePlayPause current=\(string(for: player.state))")
        player.togglePlayPause()
    }

    func play() {
        AppLog.info(self, "play requested current=\(string(for: player.state))")
        player.play()
    }

    func pause() {
        AppLog.info(self, "pause requested current=\(string(for: player.state))")
        player.pause()
    }

    func stop() {
        AppLog.info(self, "stop requested trackID=\(latestSnapshot.currentTrack?.id ?? "nil")")
        player.stop()
    }

    func next() {
        AppLog.info(self, "next requested trackID=\(latestSnapshot.currentTrack?.id ?? "nil") upcoming=\(latestSnapshot.upcoming.count)")
        player.next()
    }

    func previous() {
        let willRestart = player.currentTime > 3
        AppLog.info(self, "previous requested trackID=\(latestSnapshot.currentTrack?.id ?? "nil") currentTime=\(formattedPlaybackTime(player.currentTime)) willRestart=\(willRestart)")
        guard willRestart else {
            player.previous()
            return
        }
        // Same as what the player's own previous() does past 3 s, but this
        // seek is tracked until it lands.
        beginPlayHistoryPlay(for: player.currentItem)
        seek(to: 0)
    }

    func restartCurrentTrack() {
        guard player.currentItem != nil else {
            return
        }

        Task { @MainActor [weak self] in
            await self?.restartCurrentTrackAndPlay()
        }
    }

    /// Starts the current song again from the top and plays it. Returns
    /// once the seek has landed.
    func restartCurrentTrackAndPlay() async {
        guard player.currentItem != nil else {
            return
        }
        pendingSeekSnapshotTime = 0
        await player.seek(to: 0)
        if pendingSeekSnapshotTime == 0 {
            pendingSeekSnapshotTime = nil
        }
        beginPlayHistoryPlay(for: player.currentItem)
        player.play()
        refreshSnapshot(currentTime: 0, duration: player.duration, persistState: true)
    }

    /// Takes the tracks out of the whole queue, played songs included, as
    /// when they are deleted from the library: a played row would otherwise
    /// point at a file that no longer exists.
    func removeTracksFromQueue(trackIDs: Set<String>) {
        guard !trackIDs.isEmpty else { return }

        var removedCount = player.removeFromQueue { item in
            trackIDs.contains(Self.sourceTrackID(for: item.id))
        }

        if let currentItem = player.currentItem {
            let currentSourceID = Self.sourceTrackID(for: currentItem.id)
            if trackIDs.contains(currentSourceID) {
                AppLog.info(self, "removeTracksFromQueue skipping current track trackID=\(currentSourceID)")
                removeCurrentItemFromQueue(currentItem)
                removedCount += 1
            }
        }

        if removedCount > 0 {
            AppLog.info(self, "removeTracksFromQueue removed=\(removedCount) requested=\(trackIDs.count)")
        }
    }

    /// The library reports each deleted song on its own. The songs of one
    /// removal are taken out together, so that removing the playing song
    /// moves on past the others instead of starting each deleted one in turn.
    private func removeDeletedTracksFromQueue(_ trackIDs: [String]) {
        let isFirstOfBatch = pendingLibraryDeletions.isEmpty
        pendingLibraryDeletions.formUnion(trackIDs)
        guard isFirstOfBatch else { return }
        // The other reports of the same removal are already queued on the
        // main queue, ahead of this block.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let deleted = pendingLibraryDeletions
            pendingLibraryDeletions = []
            removeTracksFromQueue(trackIDs: deleted)
        }
    }

    func removeFromQueue(at queueIndex: Int) {
        guard let playerIndex = latestSnapshot.playerIndex else {
            return
        }
        if queueIndex == playerIndex {
            guard let currentItem = player.currentItem else {
                AppLog.warning(self, "removeFromQueue no current item to remove queueIndex=\(queueIndex)")
                return
            }
            AppLog.info(self, "removeFromQueue removing current track queueIndex=\(queueIndex) itemID=\(currentItem.id)")
            removeCurrentItemFromQueue(currentItem)
            return
        }
        guard queueIndex > playerIndex else {
            return
        }
        let upcomingIndex = queueIndex - playerIndex - 1
        AppLog.info(self, "removeFromQueue queueIndex=\(queueIndex) upcomingIndex=\(upcomingIndex)")
        player.removeFromQueue(at: upcomingIndex)
    }

    func skipToQueueTrack(at index: Int) {
        guard latestSnapshot.queue.indices.contains(index),
              let playerIndex = latestSnapshot.playerIndex
        else {
            return
        }

        guard index != playerIndex else {
            restartCurrentTrack()
            return
        }

        player.skipToQueueIndex(index)
    }

    func seek(to seconds: TimeInterval) {
        AppLog.info(self, "seek requested target=\(formattedPlaybackTime(max(seconds, 0))) from=\(formattedPlaybackTime(player.currentTime))")
        let targetTime = max(seconds, 0)
        pendingSeekSnapshotTime = targetTime
        refreshSnapshot(currentTime: targetTime, duration: player.duration)

        Task { @MainActor [weak self] in
            guard let self else { return }
            await player.seek(to: targetTime)
            // A newer seek or another track has replaced this target.
            guard pendingSeekSnapshotTime == targetTime else { return }
            pendingSeekSnapshotTime = nil
            refreshSnapshot(currentTime: targetTime, duration: player.duration, persistState: true)
        }
    }

    func setRepeatMode(_ mode: RepeatMode) {
        AppLog.info(self, "setRepeatMode from=\(player.repeatMode.rawValue) to=\(mode.rawValue)")
        player.repeatMode = mode
        refreshSnapshot(persistState: true)
    }

    func cycleRepeatMode() {
        let nextMode: RepeatMode = switch latestSnapshot.repeatMode {
        case .off: .queue
        case .queue: .track
        case .track: .off
        }
        setRepeatMode(nextMode)
    }

    func setShuffle(_ enabled: Bool) {
        AppLog.info(self, "setShuffle enabled=\(enabled)")
        player.shuffled = enabled
    }

    @discardableResult
    func shuffleUpcomingQueue() async -> Int {
        let tracks = latestSnapshot.upcoming
        guard !tracks.isEmpty else {
            return 0
        }

        let resolvedItems = resolvePlayableItems(for: tracks.shuffled())
        guard !resolvedItems.isEmpty else {
            return 0
        }

        registerTracks(for: resolvedItems)
        player.replaceUpcomingQueue(resolvedItems.map(\.item))
        return resolvedItems.count
    }

    private func registerTracks(for resolvedItems: [ResolvedPlaybackItem]) {
        for resolvedItem in resolvedItems {
            queueState.trackLookup[resolvedItem.item.id] = resolvedItem.track
        }
    }

    /// Moves on from the current item and drops it. Playback stops only when
    /// no other item can follow: with Repeat All or Repeat One, Next on the
    /// last song wraps to the first.
    private func removeCurrentItemFromQueue(_ currentItem: PlayerItem) {
        guard player.canSkipToAnotherItem else {
            player.stop()
            return
        }
        player.next()
        player.removeFromQueue(id: currentItem.id)
    }

    // MARK: - Liked Songs

    func isLiked(trackID: String) -> Bool {
        playlistStore.isLiked(trackID: trackID)
    }

    @discardableResult
    func toggleLiked(_ track: PlaybackTrack) -> LikedToggleResult {
        toggleLiked(entry: track.playlistEntry)
    }

    /// Likes or unlikes with an entry the caller built from the song's own
    /// record, so Liked Songs keeps what that record knows (album, cover).
    @discardableResult
    func toggleLiked(entry: PlaylistEntry) -> LikedToggleResult {
        let result = playlistStore.toggleLiked(entry)
        refreshSnapshot(persistState: true)
        return result
    }

    /// Likes these entries in one write and refreshes the snapshot once;
    /// see `PlaylistStore.like(_:)`. Returns the entries liked now.
    @discardableResult
    func like(entries: [PlaylistEntry]) -> [PlaylistEntry]? {
        let liked = playlistStore.like(entries)
        if liked?.isEmpty != true {
            refreshSnapshot(persistState: true)
        }
        return liked
    }

    @discardableResult
    func toggleLikedCurrentTrack() -> LikedToggleResult {
        guard let track = latestSnapshot.currentTrack else {
            return .playlistUnavailable
        }
        return toggleLiked(track)
    }

    // MARK: - Cache

    func cachedItem(for trackID: String) -> PlayerItem? {
        queueState.itemCache[trackID]
    }

    // MARK: - UI Publishing

    func setUIPublishingSuspended(_ suspended: Bool, for interface: PlaybackInterface = .appWindow) {
        let wasSuspended = isUIPublishingSuspended
        if suspended {
            visibleInterfaces.remove(interface)
        } else {
            visibleInterfaces.insert(interface)
        }
        guard isUIPublishingSuspended != wasSuspended else {
            return
        }

        player.setPeriodicTimeObserverSuspended(isUIPublishingSuspended)
        AppLog.info(self, "Playback UI publishing suspended=\(isUIPublishingSuspended)")

        if isUIPublishingSuspended {
            playbackStatusLogTimer?.invalidate()
            playbackStatusLogTimer = nil
            return
        }

        // The first interface can appear while the saved session is still
        // being restored. Saving an empty queue then would erase it.
        refreshSnapshot(
            currentTime: player.currentTime,
            duration: player.duration,
            persistState: player.queue.nowPlaying != nil,
        )
    }

    // MARK: - Persistence

    func persistPlaybackState() {
        guard let session = makePersistedSession() else {
            sessionStore.clear()
            return
        }
        sessionStore.save(session)
    }

    @discardableResult
    func restorePersistedPlaybackIfNeeded(allowAutoPlay: Bool = false) async -> Bool {
        guard !didAttemptPersistedRestore else {
            return latestSnapshot.currentTrack != nil
        }
        didAttemptPersistedRestore = true

        guard let session = sessionStore.load(),
              !session.queue.isEmpty
        else {
            return false
        }

        var tracks: [PlaybackTrack] = []
        tracks.reserveCapacity(session.queue.count)
        for persistedTrack in session.queue {
            let localFileURL = persistedTrack.localRelativePath.map { paths.absoluteAudioURL(for: $0) }
            let artworkURL = await restoredArtworkURL(
                for: persistedTrack,
                localFileURL: localFileURL,
            )
            tracks.append(
                PlaybackTrack(
                    id: persistedTrack.id,
                    title: persistedTrack.title,
                    artistName: persistedTrack.artistName,
                    albumName: persistedTrack.albumName,
                    albumID: persistedTrack.albumID,
                    artworkURL: artworkURL,
                    durationInSeconds: persistedTrack.durationInSeconds,
                    localFileURL: localFileURL,
                ),
            )
        }
        let resolvedItems = resolvePlayableItems(for: tracks)
        guard !resolvedItems.isEmpty else {
            sessionStore.clear()
            return false
        }

        let restoredTracks = resolvedItems.map(\.track)
        let restoredPlayerItems = resolvedItems.map(\.item)
        let restoredIndex = restoredCurrentIndex(for: resolvedItems, session: session)
        let restoredCurrentTrack = restoredTracks[restoredIndex]
        let restoredCurrentTime = restoredCurrentTrack.id == session.currentTrackID ? session.currentTime : 0

        queueState.currentSource = session.source
        queueState.trackLookup = Dictionary(uniqueKeysWithValues: resolvedItems.map { ($0.item.id, $0.track) })

        let restored = await player.restorePlayback(
            items: restoredPlayerItems,
            currentIndex: restoredIndex,
            shuffled: session.shuffled,
            repeatMode: session.repeatMode,
            currentTime: restoredCurrentTime,
            autoPlay: allowAutoPlay && session.shouldResumePlayback,
        )
        guard restored else {
            sessionStore.clear()
            return false
        }
        refreshSnapshot(
            currentTime: restoredCurrentTime,
            duration: player.duration,
            persistState: true,
        )
        return true
    }

    deinit {
        playbackStatusLogTimer?.invalidate()
        if let playlistsDidChangeObserver {
            NotificationCenter.default.removeObserver(playlistsDidChangeObserver)
        }
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
    }
}
