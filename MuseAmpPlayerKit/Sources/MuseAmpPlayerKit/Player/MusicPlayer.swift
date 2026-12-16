//
//  MusicPlayer.swift
//  MuseAmpPlayerKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import AVFoundation
import Foundation
import MediaPlayer

@MainActor
public protocol MusicPlayerDelegate: AnyObject {
    func musicPlayer(_ player: MusicPlayer, didChangeState state: PlaybackState)
    func musicPlayer(_ player: MusicPlayer, didTransitionTo item: PlayerItem?, reason: TransitionReason)
    func musicPlayer(_ player: MusicPlayer, didChangeQueue snapshot: QueueSnapshot)
    func musicPlayer(_ player: MusicPlayer, didUpdateTime currentTime: TimeInterval, duration: TimeInterval)
    func musicPlayer(_ player: MusicPlayer, didFailItem item: PlayerItem, error: any Error)
    func musicPlayerDidReachEndOfQueue(_ player: MusicPlayer)
}

public extension MusicPlayerDelegate {
    func musicPlayer(_: MusicPlayer, didChangeState _: PlaybackState) {}
    func musicPlayer(_: MusicPlayer, didTransitionTo _: PlayerItem?, reason _: TransitionReason) {}
    func musicPlayer(_: MusicPlayer, didChangeQueue _: QueueSnapshot) {}
    func musicPlayer(_: MusicPlayer, didUpdateTime _: TimeInterval, duration _: TimeInterval) {}
    func musicPlayer(_: MusicPlayer, didFailItem _: PlayerItem, error _: any Error) {}
    func musicPlayerDidReachEndOfQueue(_: MusicPlayer) {}
}

@MainActor
public final class MusicPlayer {
    // MARK: - Public Properties

    public weak var delegate: (any MusicPlayerDelegate)?

    public private(set) var state: PlaybackState = .idle

    public internal(set) var currentItem: PlayerItem?

    public var currentTime: TimeInterval {
        let time = engine.currentTime()
        guard time.isValid, !time.isIndefinite else { return 0 }
        return time.seconds
    }

    public var duration: TimeInterval {
        guard let item = engine.currentAVItem else { return 0 }
        let dur = item.duration
        guard dur.isValid, !dur.isIndefinite else { return 0 }
        return dur.seconds
    }

    public var queue: QueueSnapshot {
        playbackQueue.snapshot()
    }

    public var shuffled: Bool {
        get { playbackQueue.shuffled }
        set {
            playbackQueue.setShuffle(newValue)
            notifyPlaybackModeChanged()
        }
    }

    public var repeatMode: RepeatMode {
        get { playbackQueue.repeatMode }
        set {
            playbackQueue.repeatMode = newValue
            notifyPlaybackModeChanged()
        }
    }

    public var timeUpdateInterval: TimeInterval = 0.1

    var isPeriodicTimeObserverSuspended = false

    /// Whether sound was playing when the current audio interruption began.
    /// Only then may the end of the interruption resume playback; any
    /// explicit play, pause or stop in between clears it.
    var wasPlayingBeforeInterruption = false

    // MARK: - Internal

    var playbackQueue = PlaybackQueue()
    let logger: any MusicPlayerLogger
    let engine: any AudioPlaybackEngine
    let sessionManager: AudioSessionManager
    let mediaCenterCoordinator: MediaCenterCoordinator
    let nowPlayingManager: NowPlayingInfoManager
    let remoteCommandManager: RemoteCommandManager

    var timeObserver: Any?
    var itemEndObserver: (any NSObjectProtocol)?
    var itemEndGeneration: UInt64 = 0
    var statusObservation: NSKeyValueObservation?
    var bufferEmptyObservation: NSKeyValueObservation?
    var likelyToKeepUpObservation: NSKeyValueObservation?
    var likeCommandHandler: (() -> Bool)?
    var likeCommandLocalizedTitle = String(localized: "Like", bundle: .module)
    var likeCommandLocalizedShortTitle: String?
    var currentItemLiked = false

    // MARK: - Init

    public convenience init(logger: any MusicPlayerLogger = NoopMusicPlayerLogger()) {
        self.init(engine: AVPlayerEngine(logger: logger), logger: logger)
    }

    init(engine: any AudioPlaybackEngine, logger: any MusicPlayerLogger = NoopMusicPlayerLogger()) {
        let mediaCenterCoordinator = MediaCenterCoordinator(engine: engine, logger: logger)
        self.logger = logger
        self.engine = engine
        sessionManager = AudioSessionManager(logger: logger)
        self.mediaCenterCoordinator = mediaCenterCoordinator
        nowPlayingManager = NowPlayingInfoManager(publisher: mediaCenterCoordinator)
        remoteCommandManager = RemoteCommandManager(provider: mediaCenterCoordinator)
        commonInit()
    }

    private func commonInit() {
        log(.info, "initialized")
        sessionManager.configure(
            onInterruptionBegan: { [weak self] in
                Task { @MainActor in
                    self?.handleInterruptionBegan()
                }
            },
            onInterruptionEnded: { [weak self] shouldResume in
                Task { @MainActor in
                    self?.handleInterruptionEnded(shouldResume: shouldResume)
                }
            },
            onRouteOldDeviceUnavailable: { [weak self] in
                Task { @MainActor in
                    self?.log(.warning, "audio route old device unavailable; pausing playback")
                    self?.pause()
                }
            },
        )
    }

    // Cleanup is handled by stop() — callers should call stop() before releasing.

    // MARK: - Audio Interruptions

    func handleInterruptionBegan() {
        let wasPlaying = state == .playing || state == .buffering
        log(.warning, "audio interruption began wasPlaying=\(wasPlaying)")
        sessionManager.noteDeactivatedBySystem()
        pause()
        wasPlayingBeforeInterruption = wasPlaying
    }

    func handleInterruptionEnded(shouldResume: Bool) {
        guard shouldResume, wasPlayingBeforeInterruption else {
            log(
                .info,
                "audio interruption ended; staying paused shouldResume=\(shouldResume) wasPlaying=\(wasPlayingBeforeInterruption)",
            )
            wasPlayingBeforeInterruption = false
            return
        }
        log(.info, "audio interruption ended; resuming playback")
        play()
    }

    // MARK: - Internal Helpers

    func notifyPlaybackModeChanged() {
        preloadNextItem()
        publishQueueChange()
    }

    /// Tells the system controls and the delegate that the queue changed.
    /// The lock screen, Control Center and CarPlay enable Next from the
    /// queue, and with repeat off Next on the last song ends the queue and
    /// clears it, so every queue edit has to refresh them, not only a move to
    /// another song.
    func publishQueueChange() {
        let snap = queue
        remoteCommandManager.updateEnabledCommands(queue: snap)
        delegate?.musicPlayer(self, didChangeQueue: snap)
    }

    func log(
        _ level: MusicPlayerLogLevel,
        _ message: @autoclosure () -> String,
    ) {
        logger.log(level: level, component: "MusicPlayer", message: message())
    }

    func describe(item: PlayerItem?) -> String {
        guard let item else { return "nil" }
        return "\(item.id) | \(item.title) | \(item.artist)"
    }

    func describe(queue snapshot: QueueSnapshot) -> String {
        "history=\(snapshot.history.count) current=\(describe(item: snapshot.nowPlaying)) upcoming=\(snapshot.upcoming.count) total=\(snapshot.totalCount) shuffled=\(snapshot.shuffled) repeat=\(snapshot.repeatMode)"
    }

    func setState(_ newState: PlaybackState) {
        guard state != newState else { return }
        log(.info, "state changed \(state) -> \(newState)")
        state = newState
        nowPlayingManager.updatePlaybackState(newState)
        delegate?.musicPlayer(self, didChangeState: newState)
    }

    var canHandleLikeCommand: Bool {
        currentItem != nil && likeCommandHandler != nil
    }

    func refreshLikeCommand() {
        remoteCommandManager.updateLikeCommand(
            isEnabled: canHandleLikeCommand,
            isActive: currentItemLiked,
            localizedTitle: likeCommandLocalizedTitle,
            localizedShortTitle: likeCommandLocalizedShortTitle,
        )
    }

    func handleLikeCommand() -> MPRemoteCommandHandlerStatus {
        guard currentItem != nil else {
            return .noActionableNowPlayingItem
        }
        guard let likeCommandHandler else {
            return .commandFailed
        }
        return likeCommandHandler() ? .success : .commandFailed
    }
}

public extension MusicPlayer {
    func setPeriodicTimeObserverSuspended(_ suspended: Bool) {
        guard isPeriodicTimeObserverSuspended != suspended else {
            log(.verbose, "setPeriodicTimeObserverSuspended ignored suspended=\(suspended)")
            return
        }

        isPeriodicTimeObserverSuspended = suspended
        log(.info, "setPeriodicTimeObserverSuspended suspended=\(suspended)")

        if suspended {
            if let observer = timeObserver {
                log(.verbose, "removing time observer because updates are suspended")
                engine.removeTimeObserver(observer)
                timeObserver = nil
            }
            return
        }

        guard currentItem != nil else {
            log(.verbose, "time observer resume deferred because current item is missing")
            return
        }

        setupTimeObserver()
    }

    func configureLikeCommand(
        title: String? = nil,
        shortTitle: String? = nil,
        handler: (() -> Bool)? = nil,
    ) {
        likeCommandLocalizedTitle = title ?? String(localized: "Like", bundle: .module)
        likeCommandLocalizedShortTitle = shortTitle
        likeCommandHandler = handler
        refreshLikeCommand()
    }

    func setCurrentItemLiked(_ isLiked: Bool) {
        currentItemLiked = isLiked
        refreshLikeCommand()
    }
}
