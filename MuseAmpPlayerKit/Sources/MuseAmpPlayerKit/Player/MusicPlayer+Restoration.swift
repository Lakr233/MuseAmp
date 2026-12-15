//
//  MusicPlayer+Restoration.swift
//  MuseAmpPlayerKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import AVFoundation
import CoreMedia

public extension MusicPlayer {
    @discardableResult
    func restorePlayback(
        items: [PlayerItem],
        currentIndex: Int,
        shuffled: Bool,
        repeatMode: RepeatMode,
        currentTime: TimeInterval,
        autoPlay: Bool,
    ) async -> Bool {
        guard !items.isEmpty else {
            log(.warning, "restorePlayback ignored because items are empty")
            return false
        }

        let clampedCurrentIndex = min(max(currentIndex, 0), items.count - 1)
        log(
            .info,
            "restorePlayback count=\(items.count) currentIndex=\(clampedCurrentIndex) shuffled=\(shuffled) repeatMode=\(repeatMode) currentTime=\(currentTime) autoPlay=\(autoPlay)",
        )

        playbackQueue.restore(
            items: items,
            currentIndex: clampedCurrentIndex,
            shuffled: shuffled,
            repeatMode: repeatMode,
        )

        preparePlaybackSession()

        guard let item = playbackQueue.nowPlaying else {
            log(.warning, "restorePlayback failed because no nowPlaying item could be produced")
            return false
        }

        attachItem(item)
        preloadNextItem()
        let snap = prepareNowPlaying(for: item)

        let clampedCurrentTime = max(0, currentTime)
        if clampedCurrentTime > 0 {
            let seekTime = CMTime(seconds: clampedCurrentTime, preferredTimescale: 600)
            _ = await engine.seek(to: seekTime)
        }
        nowPlayingManager.updateElapsedTime(clampedCurrentTime)

        finalizeTransition(to: item, snapshot: snap, reason: .natural, shouldPlay: autoPlay)
        log(.verbose, "restorePlayback completed \(describe(queue: snap))")
        return true
    }
}
