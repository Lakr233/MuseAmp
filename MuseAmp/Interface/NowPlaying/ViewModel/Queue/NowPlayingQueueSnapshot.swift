//
//  NowPlayingQueueSnapshot.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpPlayerKit

nonisolated enum NowPlayingQueueRowID: Hashable, Sendable {
    case controls
    case emptyQueue
    case footer
    case track(trackID: String, occurrence: Int)
}

struct NowPlayingQueueHeaderContent: Equatable {
    let title: String
    let repeatMode: RepeatMode
    let isShuffleFeedbackActive: Bool
    let isShuffleEnabled: Bool
}

struct NowPlayingQueueFooterContent: Equatable {
    let remainingCount: Int
    let totalMinutes: Int
}

struct NowPlayingQueueItemContent: Hashable, Identifiable {
    let id: NowPlayingQueueRowID
    let title: String
    let subtitle: String
    let artworkURL: URL?
    let queueIndex: Int
    let isCurrent: Bool
    let isPlayed: Bool

    var positionText: String {
        isCurrent ? "\u{25B6}\u{FE0E} \(queueIndex + 1)" : "\(queueIndex + 1)"
    }
}

struct NowPlayingQueueSnapshot: Equatable {
    let historyItems: [NowPlayingQueueItemContent]
    let upcomingItems: [NowPlayingQueueItemContent]
    let headerContent: NowPlayingQueueHeaderContent
    let footerContent: NowPlayingQueueFooterContent?

    static let empty = NowPlayingQueueSnapshot(
        historyItems: [],
        upcomingItems: [],
        headerContent: NowPlayingQueueHeaderContent(
            title: String(localized: "Player Queue"),
            repeatMode: .off,
            isShuffleFeedbackActive: false,
            isShuffleEnabled: false,
        ),
        footerContent: nil,
    )

    static func make(
        queue: [PlaybackTrack],
        playerIndex: Int?,
        repeatMode: RepeatMode,
        isShuffleFeedbackActive: Bool,
        title: String,
        historyLimit: Int = NowPlayingListSectionView.Layout.maxVisibleHistoryTracks,
        queueLimit: Int = NowPlayingListSectionView.Layout.maxVisibleQueueTracks,
    ) -> NowPlayingQueueSnapshot {
        var occurrences: [String: Int] = [:]
        var allHistory: [NowPlayingQueueItemContent] = []
        var allQueue: [NowPlayingQueueItemContent] = []

        allHistory.reserveCapacity(playerIndex ?? 0)
        allQueue.reserveCapacity(queue.count)

        for (queueIndex, track) in queue.enumerated() {
            let occurrence = occurrences[track.id, default: 0]
            occurrences[track.id] = occurrence + 1

            let isHistoryTrack = playerIndex.map { queueIndex < $0 } ?? false
            let item = NowPlayingQueueItemContent(
                id: .track(trackID: track.id, occurrence: occurrence),
                title: track.title.sanitizedTrackTitle,
                subtitle: track.artistName,
                artworkURL: track.artworkURL,
                queueIndex: queueIndex,
                isCurrent: queueIndex == playerIndex,
                isPlayed: isHistoryTrack,
            )

            if isHistoryTrack {
                allHistory.append(item)
            } else {
                allQueue.append(item)
            }
        }

        // Shuffle reorders only the songs still to come, and a single one has
        // no other order.
        let upcomingCount = playerIndex.map { queue.count - $0 - 1 } ?? 0

        return NowPlayingQueueSnapshot(
            historyItems: Array(allHistory.suffix(historyLimit)),
            upcomingItems: Array(allQueue.prefix(queueLimit)),
            headerContent: NowPlayingQueueHeaderContent(
                title: title,
                repeatMode: repeatMode,
                isShuffleFeedbackActive: isShuffleFeedbackActive,
                isShuffleEnabled: upcomingCount > 1,
            ),
            footerContent: makeFooterContent(
                queue: queue,
                playerIndex: playerIndex,
                queueLimit: queueLimit,
            ),
        )
    }

    private static func makeFooterContent(
        queue: [PlaybackTrack],
        playerIndex: Int?,
        queueLimit: Int,
    ) -> NowPlayingQueueFooterContent? {
        guard let playerIndex else { return nil }
        let totalUpcoming = queue.count - playerIndex
        guard totalUpcoming > queueLimit else { return nil }
        let totalSeconds = queue[playerIndex...].reduce(0.0) { $0 + ($1.durationInSeconds ?? 0) }
        return NowPlayingQueueFooterContent(
            remainingCount: totalUpcoming - queueLimit,
            totalMinutes: Int((totalSeconds / 60).rounded()),
        )
    }
}
