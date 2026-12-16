//
//  PlaybackController+Delegate.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import Foundation
import MuseAmpPlayerKit

extension PlaybackController: MusicPlayerDelegate {
    func musicPlayer(_: MuseAmpPlayerKit.MusicPlayer, didChangeState state: PlaybackState) {
        updatePlayHistoryPlayback(isPlaying: state == .playing)
        AppLog.info(
            self,
            "didChangeState previous=\(string(for: latestSnapshot.state)) new=\(string(for: state)) trackID=\(latestSnapshot.currentTrack?.id ?? "nil")",
        )
        refreshSnapshot(persistState: true)
    }

    func musicPlayer(_ player: MuseAmpPlayerKit.MusicPlayer, didTransitionTo item: PlayerItem?, reason: TransitionReason) {
        let fromID = latestSnapshot.currentTrack?.id ?? "nil"
        let toID = item.map { Self.sourceTrackID(for: $0.id) } ?? "nil"
        AppLog.info(
            self,
            "didTransitionTo from=\(fromID) to=\(toID) reason=\(String(describing: reason))",
        )
        beginPlayHistoryPlay(for: item)
        // A seek in progress was for the item just left.
        pendingSeekSnapshotTime = nil

        if shouldResetCurrentTimeForTrackRepeatTransition(
            player: player,
            item: item,
            reason: reason,
        ) {
            refreshSnapshot(currentTime: 0, duration: player.duration, persistState: true)
            return
        }

        refreshSnapshot(persistState: true)
    }

    func musicPlayer(_: MuseAmpPlayerKit.MusicPlayer, didChangeQueue snapshot: QueueSnapshot) {
        AppLog.info(
            self,
            "didChangeQueue total=\(snapshot.totalCount) current=\(snapshot.currentIndex.map(String.init) ?? "nil") upcoming=\(snapshot.upcoming.count) shuffled=\(snapshot.shuffled) repeat=\(snapshot.repeatMode.rawValue)",
        )
        refreshSnapshot(persistState: true)
    }

    func musicPlayer(_: MuseAmpPlayerKit.MusicPlayer, didUpdateTime currentTime: TimeInterval, duration: TimeInterval) {
        updatePlayHistoryTime(duration: duration)
        guard !isUIPublishingSuspended, pendingSeekSnapshotTime == nil else { return }
        latestSnapshot = latestSnapshot.withTime(
            currentTime,
            duration: resolvedSnapshotDuration(explicitDuration: duration, currentTrack: latestSnapshot.currentTrack),
        )
        playbackTimeSubject.send((latestSnapshot.currentTime, latestSnapshot.duration))
    }

    func musicPlayer(_: MuseAmpPlayerKit.MusicPlayer, didFailItem item: PlayerItem, error: any Error) {
        AppLog.error(self, "didFailItem trackID=\(Self.sourceTrackID(for: item.id)) error=\(error)")
        refreshSnapshot(persistState: true)
    }

    func musicPlayerDidReachEndOfQueue(_: MuseAmpPlayerKit.MusicPlayer) {
        AppLog.info(
            self,
            "didReachEndOfQueue total=\(latestSnapshot.queue.count) repeat=\(latestSnapshot.repeatMode.rawValue)",
        )
    }

    static let playerLogger: any MusicPlayerLogger = PlaybackControllerPlayerLogger()
}

private struct PlaybackControllerPlayerLogger: MusicPlayerLogger {
    func log(level: MusicPlayerLogLevel, component: String, message: String) {
        let content = "[\(component)] \(message)"
        switch level {
        case .verbose:
            AppLog.verbose(PlaybackController.self, content)
        case .info:
            AppLog.info(PlaybackController.self, content)
        case .warning:
            AppLog.warning(PlaybackController.self, content)
        case .error:
            AppLog.error(PlaybackController.self, content)
        }
    }
}
