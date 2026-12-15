//
//  PlaybackController+Snapshot.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AVFoundation
import Foundation
import MuseAmpPlayerKit

// MARK: - Snapshot Management

extension PlaybackController {
    func refreshSnapshot(
        currentTime: TimeInterval? = nil,
        duration: TimeInterval? = nil,
        persistState: Bool = false,
    ) {
        let queue = player.queue
        if queue.totalCount == 0 {
            queueState.reset()
            pendingSeekSnapshotTime = nil
        }

        if canPerformLightweightSnapshotRefresh(
            queue: queue,
            currentTime: currentTime,
            duration: duration,
        ) {
            publishLightweightSnapshot(
                currentTime: currentTime,
                duration: duration,
                persistState: persistState,
            )
            return
        }

        AppLog.verbose(
            self,
            "refreshSnapshot full state=\(string(for: player.state)) queueTotal=\(queue.totalCount) persist=\(persistState)",
        )
        let orderedQueue = queue.orderedItems.compactMap(track(for:))
        let playerIndex = queue.currentIndex.flatMap { index in
            orderedQueue.indices.contains(index) ? index : nil
        }
        let currentTrack = playerIndex.flatMap { orderedQueue[$0] }
        if currentTrack?.id != latestSnapshot.currentTrack?.id {
            pendingSeekSnapshotTime = nil
        }
        let resolvedCurrentTime = resolvedSnapshotCurrentTime(
            explicitCurrentTime: currentTime,
            state: player.state,
            currentTrack: currentTrack,
        )
        let nextSnapshot = PlaybackSnapshot(
            state: player.state,
            queue: orderedQueue,
            playerIndex: playerIndex,
            currentTime: resolvedCurrentTime,
            duration: duration ?? player.duration,
            repeatMode: player.repeatMode,
            shuffled: queue.shuffled,
            source: queueState.currentSource,
            isCurrentTrackLiked: currentTrack.map { playlistStore.isLiked(trackID: $0.id) } ?? false,
            outputDevice: currentOutputDevice(),
        )
        commitSnapshot(nextSnapshot, persistState: persistState)
    }

    func canPerformLightweightSnapshotRefresh(
        queue: QueueSnapshot,
        currentTime: TimeInterval?,
        duration: TimeInterval?,
    ) -> Bool {
        guard currentTime != nil || duration != nil else {
            return false
        }
        guard queue.totalCount > 0,
              latestSnapshot.queue.count == queue.totalCount,
              latestSnapshot.playerIndex == queue.currentIndex,
              latestSnapshot.state == player.state,
              latestSnapshot.repeatMode == player.repeatMode,
              latestSnapshot.shuffled == queue.shuffled,
              track(for: player.currentItem) == latestSnapshot.currentTrack
        else {
            return false
        }
        return true
    }

    func publishLightweightSnapshot(
        currentTime: TimeInterval?,
        duration: TimeInterval?,
        persistState: Bool,
    ) {
        let nextSnapshot = latestSnapshot.withTime(
            resolvedSnapshotCurrentTime(
                explicitCurrentTime: currentTime,
                state: latestSnapshot.state,
                currentTrack: latestSnapshot.currentTrack,
            ),
            duration: duration ?? player.duration,
        )
        commitSnapshot(nextSnapshot, persistState: persistState)
    }

    private func commitSnapshot(_ nextSnapshot: PlaybackSnapshot, persistState: Bool) {
        latestSnapshot = nextSnapshot
        if !isUIPublishingSuspended {
            snapshot = nextSnapshot
        }
        updatePlaybackStatusLogTimer()
        player.setCurrentItemLiked(nextSnapshot.isCurrentTrackLiked)
        if persistState {
            persistPlaybackState()
        }
    }

    func handleRouteChange(reason: AVAudioSession.RouteChangeReason?) {
        if let reason {
            AppLog.info(self, "Audio route changed reason=\(String(describing: reason))")
        } else {
            AppLog.info(self, "Audio route changed")
        }
        refreshSnapshot(persistState: true)
    }

    func updatePlaybackStatusLogTimer() {
        guard shouldEmitPeriodicPlaybackStatusLog else {
            playbackStatusLogTimer?.invalidate()
            playbackStatusLogTimer = nil
            return
        }

        guard playbackStatusLogTimer == nil else {
            return
        }

        let timer = Timer.scheduledTimer(
            withTimeInterval: Self.periodicPlaybackStatusLogInterval,
            repeats: true,
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.logPeriodicPlaybackStatus()
            }
        }
        timer.tolerance = 1
        playbackStatusLogTimer = timer
    }

    var shouldEmitPeriodicPlaybackStatusLog: Bool {
        !isUIPublishingSuspended && latestSnapshot.state == .playing && latestSnapshot.currentTrack != nil
    }

    func logPeriodicPlaybackStatus() {
        guard shouldEmitPeriodicPlaybackStatusLog else {
            playbackStatusLogTimer?.invalidate()
            playbackStatusLogTimer = nil
            return
        }

        let trackID = latestSnapshot.currentTrack?.id ?? "nil"
        let title = latestSnapshot.currentTrack?.title ?? "nil"
        let artist = latestSnapshot.currentTrack?.artistName ?? "nil"
        let output = latestSnapshot.outputDevice.map { "\($0.name) [\($0.kind.rawValue)]" } ?? "nil"

        AppLog.info(
            self,
            "Periodic playback status state=\(string(for: latestSnapshot.state)) trackID=\(trackID) title=\"\(sanitizedLogText(title))\" artist=\"\(sanitizedLogText(artist))\" progress=\(formattedPlaybackTime(latestSnapshot.currentTime))/\(formattedPlaybackTime(latestSnapshot.duration)) history=\(latestSnapshot.history.count) upcoming=\(latestSnapshot.upcoming.count) shuffled=\(latestSnapshot.shuffled) repeat=\(latestSnapshot.repeatMode.rawValue) output=\(output)",
        )
    }

    func shouldResetCurrentTimeForTrackRepeatTransition(
        player: MuseAmpPlayerKit.MusicPlayer,
        item: PlayerItem?,
        reason: TransitionReason,
    ) -> Bool {
        guard case .natural = reason,
              player.repeatMode == .track,
              let item,
              let currentTrack = latestSnapshot.currentTrack
        else {
            return false
        }

        return Self.sourceTrackID(for: item.id) == currentTrack.id
    }

    func resolvedSnapshotCurrentTime(
        explicitCurrentTime: TimeInterval?,
        state: PlaybackState,
        currentTrack: PlaybackTrack?,
    ) -> TimeInterval {
        if let explicitCurrentTime {
            return explicitCurrentTime
        }

        guard currentTrack != nil,
              shouldKeepPendingSeekSnapshotTime(for: state),
              let pendingSeekSnapshotTime
        else {
            return player.currentTime
        }

        return pendingSeekSnapshotTime
    }

    func shouldKeepPendingSeekSnapshotTime(for state: PlaybackState) -> Bool {
        switch state {
        case .idle, .paused, .error:
            true
        case .playing, .buffering:
            false
        }
    }

    func currentOutputDevice() -> PlaybackOutputDevice? {
        PlaybackOutputDevice(currentRoute: AVAudioSession.sharedInstance().currentRoute)
    }

    func string(for state: PlaybackState) -> String {
        if case let .error(message) = state {
            return "error(\(sanitizedLogText(message)))"
        }
        return String(describing: state)
    }
}
