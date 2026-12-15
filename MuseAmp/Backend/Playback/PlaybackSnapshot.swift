//
//  PlaybackSnapshot.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpPlayerKit

nonisolated struct PlaybackSnapshot {
    let state: PlaybackState
    let queue: [PlaybackTrack]
    let playerIndex: Int?
    let currentTime: TimeInterval
    let duration: TimeInterval
    let repeatMode: RepeatMode
    let shuffled: Bool
    let source: PlaybackSource?
    let isCurrentTrackLiked: Bool
    let outputDevice: PlaybackOutputDevice?

    var currentTrack: PlaybackTrack? {
        guard let playerIndex,
              queue.indices.contains(playerIndex)
        else {
            return nil
        }
        return queue[playerIndex]
    }

    var history: [PlaybackTrack] {
        guard let playerIndex else {
            return []
        }
        return Array(queue.prefix(playerIndex))
    }

    var upcoming: [PlaybackTrack] {
        guard let playerIndex else {
            return []
        }
        let nextIndex = playerIndex + 1
        guard queue.indices.contains(nextIndex) else {
            return []
        }
        return Array(queue[nextIndex...])
    }

    func withTime(_ currentTime: TimeInterval, duration: TimeInterval) -> PlaybackSnapshot {
        PlaybackSnapshot(
            state: state,
            queue: queue,
            playerIndex: playerIndex,
            currentTime: currentTime,
            duration: duration,
            repeatMode: repeatMode,
            shuffled: shuffled,
            source: source,
            isCurrentTrackLiked: isCurrentTrackLiked,
            outputDevice: outputDevice,
        )
    }

    static let empty = PlaybackSnapshot(
        state: .idle,
        queue: [],
        playerIndex: nil,
        currentTime: 0,
        duration: 0,
        repeatMode: .off,
        shuffled: false,
        source: nil,
        isCurrentTrackLiked: false,
        outputDevice: nil,
    )
}

nonisolated func formattedPlaybackTime(_ seconds: TimeInterval) -> String {
    let totalSeconds = max(Int(seconds.rounded(.down)), 0)
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let secs = totalSeconds % 60

    if hours > 0 {
        return String(format: "%d:%02d:%02d", hours, minutes, secs)
    }
    return String(format: "%d:%02d", minutes, secs)
}

nonisolated func formattedDuration(millis: Int) -> String {
    formattedPlaybackTime(TimeInterval(millis) / 1000)
}

nonisolated func formattedDuration(seconds: Int) -> String {
    formattedPlaybackTime(TimeInterval(seconds))
}
