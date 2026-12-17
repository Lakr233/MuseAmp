//
//  MusicPlayer+ImmediateStart.swift
//  MuseAmpPlayerKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import AVFoundation
import CoreMedia

public extension MusicPlayer {
    /// Starts `item` at `startTime` without playing its opening first.
    ///
    /// With a queue it is inserted after the current item and becomes
    /// current, so the rest of the queue (and its order before shuffle) is
    /// kept. Without a queue it plays alone. The engine seeks before it
    /// plays, in the order `restorePlayback` uses.
    func startItemImmediately(_ item: PlayerItem, at startTime: TimeInterval) async {
        log(.info, "startItemImmediately item=\(describe(item: item)) startTime=\(startTime)")
        if playbackQueue.nowPlaying == nil {
            playbackQueue.load(items: [item], startIndex: 0, shuffle: false)
            preparePlaybackSession()
        } else {
            playbackQueue.playNext([item])
            guard playbackQueue.advance() != nil else {
                log(.warning, "startItemImmediately could not move to the inserted item")
                return
            }
        }
        guard let current = playbackQueue.nowPlaying else {
            log(.warning, "startItemImmediately found no item to play")
            return
        }
        await startAttached(current, at: startTime, reason: .userNext)
    }

    /// Fresh playback of `items` from `startIndex`, starting at `startTime`
    /// without playing the opening first. No shuffle: the caller picked the
    /// track and the moment.
    func startPlayback(items: [PlayerItem], startIndex: Int, at startTime: TimeInterval) async {
        guard items.indices.contains(startIndex) else {
            log(.warning, "startPlayback(at:) ignored count=\(items.count) startIndex=\(startIndex)")
            return
        }
        log(.info, "startPlayback(at:) count=\(items.count) startIndex=\(startIndex) startTime=\(startTime)")
        playbackQueue.load(items: items, startIndex: startIndex, shuffle: false)
        preparePlaybackSession()
        guard let current = playbackQueue.nowPlaying else {
            return
        }
        await startAttached(current, at: startTime, reason: .natural)
    }
}

extension MusicPlayer {
    /// Attaches `item`, seeks while paused, then plays. Replacing the engine
    /// item keeps the current rate, so the engine is paused first; otherwise
    /// the new song's opening would sound during the seek.
    func startAttached(_ item: PlayerItem, at startTime: TimeInterval, reason: TransitionReason) async {
        engine.pause()
        attachItem(item)
        preloadNextItem()
        let snapshot = prepareNowPlaying(for: item)
        let clampedTime = max(0, startTime)
        if clampedTime > 0 {
            _ = await engine.seek(to: CMTime(seconds: clampedTime, preferredTimescale: 600))
        }
        // Another request may have replaced the item during the seek; it
        // then owns the transition.
        guard currentItem?.id == item.id else {
            log(.verbose, "startAttached superseded item=\(describe(item: item))")
            return
        }
        nowPlayingManager.updateElapsedTime(clampedTime)
        finalizeTransition(to: item, snapshot: snapshot, reason: reason, shouldPlay: true)
        log(.verbose, "startAttached completed \(describe(queue: snapshot))")
    }
}
