//
//  PlaybackController+LyricStart.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpPlayerKit

extension PlaybackController {
    /// Plays `track` from `startTime`, the moment the user picked in a
    /// lyrics result (SEARCH_DESIGN 2.3), keeping the current queue:
    /// - `track` is current: seek, then play.
    /// - Something else is queued: `track` is inserted after it and starts
    ///   at once, without its opening.
    /// - Nothing is queued: `queueIfIdle` plays from `track` at that time.
    ///
    /// Returns false when `track` cannot be played; nothing else plays then.
    @discardableResult
    func play(
        _ track: PlaybackTrack,
        at startTime: TimeInterval,
        queueIfIdle: [PlaybackTrack],
        source: PlaybackSource,
    ) async -> Bool {
        let time = max(0, startTime)
        if player.currentItem != nil, latestSnapshot.currentTrack?.id == track.id {
            AppLog.info(self, "play(at:) seeking current track trackID=\(track.id) time=\(formattedPlaybackTime(time))")
            pendingSeekSnapshotTime = time
            refreshSnapshot(currentTime: time, duration: player.duration)
            await player.seek(to: time)
            player.play()
            refreshSnapshot(currentTime: time, duration: player.duration, persistState: true)
            return true
        }

        if player.queue.totalCount > 0 {
            guard let resolved = resolvePlayableItems(for: [track]).first else {
                AppLog.warning(self, "play(at:) found the track unplayable trackID=\(track.id)")
                return false
            }
            AppLog.info(self, "play(at:) inserting after current trackID=\(track.id) time=\(formattedPlaybackTime(time))")
            queueState.trackLookup[resolved.item.id] = resolved.track
            pendingSeekSnapshotTime = time
            await player.startItemImmediately(resolved.item, at: time)
            refreshSnapshot(currentTime: time, duration: player.duration, persistState: true)
            return true
        }

        let queueTracks = queueIfIdle.contains { $0.id == track.id } ? queueIfIdle : [track]
        let resolvedItems = resolvePlayableItems(for: queueTracks)
        guard let startIndex = resolvedItems.firstIndex(where: { $0.track.id == track.id }) else {
            AppLog.warning(self, "play(at:) found the track unplayable trackID=\(track.id)")
            return false
        }
        AppLog.info(self, "play(at:) starting queue count=\(resolvedItems.count) startIndex=\(startIndex) time=\(formattedPlaybackTime(time))")
        queueState.currentSource = source
        queueState.trackLookup = Dictionary(uniqueKeysWithValues: resolvedItems.map { ($0.item.id, $0.track) })
        pendingSeekSnapshotTime = time
        await player.startPlayback(items: resolvedItems.map(\.item), startIndex: startIndex, at: time)
        refreshSnapshot(currentTime: time, duration: player.duration, persistState: true)
        return true
    }
}
