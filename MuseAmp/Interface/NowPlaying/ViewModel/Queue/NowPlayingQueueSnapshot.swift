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

/// Every song after the current one to the end of the queue, listed or not.
struct NowPlayingQueueFooterContent: Equatable {
    /// How many songs follow the current one.
    let remainingCount: Int
    /// Their total length in whole minutes; a song without a duration adds 0.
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
    /// Played songs just before the current one, oldest first.
    let historyItems: [NowPlayingQueueItemContent]
    /// The current song, then the songs after it.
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

    /// Shows up to `historyLimit` played songs before the current one and
    /// `upcomingLimit` songs after it. When more songs follow those, a footer
    /// gives the count and total minutes of every song after the current one,
    /// to the end of the queue. Rows are built only for the songs shown, so a
    /// long queue costs a pass over its IDs, not a row for every song.
    static func make(
        queue: [PlaybackTrack],
        playerIndex: Int?,
        repeatMode: RepeatMode,
        isShuffleFeedbackActive: Bool,
        title: String,
        historyLimit: Int = NowPlayingListSectionView.Layout.maxVisibleHistoryTracks,
        upcomingLimit: Int = NowPlayingListSectionView.Layout.maxVisibleUpcomingTracks,
    ) -> NowPlayingQueueSnapshot {
        let queueStart = playerIndex.map { min(max($0, 0), queue.count) } ?? 0
        let currentCount = playerIndex.map { queue.indices.contains($0) ? 1 : 0 } ?? 0
        let historyStart = max(queueStart - max(historyLimit, 0), 0)
        let queueEnd = min(queueStart + currentCount + max(upcomingLimit, 0), queue.count)

        // A row is told apart from other plays of the same song by how many
        // came before it, so songs ahead of the visible window still count.
        var occurrences: [String: Int] = [:]
        for track in queue[..<historyStart] {
            occurrences[track.id, default: 0] += 1
        }

        var historyItems: [NowPlayingQueueItemContent] = []
        var upcomingItems: [NowPlayingQueueItemContent] = []
        historyItems.reserveCapacity(queueStart - historyStart)
        upcomingItems.reserveCapacity(queueEnd - queueStart)

        for queueIndex in historyStart ..< queueEnd {
            let track = queue[queueIndex]
            let occurrence = occurrences[track.id, default: 0]
            occurrences[track.id] = occurrence + 1

            let isHistoryTrack = queueIndex < queueStart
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
                historyItems.append(item)
            } else {
                upcomingItems.append(item)
            }
        }

        // Shuffle reorders only the songs still to come, and a single one has
        // no other order.
        let upcomingCount = playerIndex.map { queue.count - $0 - 1 } ?? 0

        return NowPlayingQueueSnapshot(
            historyItems: historyItems,
            upcomingItems: upcomingItems,
            headerContent: NowPlayingQueueHeaderContent(
                title: title,
                repeatMode: repeatMode,
                isShuffleFeedbackActive: isShuffleFeedbackActive,
                isShuffleEnabled: upcomingCount > 1,
            ),
            footerContent: makeFooterContent(
                queue: queue,
                playerIndex: playerIndex,
                upcomingLimit: upcomingLimit,
            ),
        )
    }

    private static func makeFooterContent(
        queue: [PlaybackTrack],
        playerIndex: Int?,
        upcomingLimit: Int,
    ) -> NowPlayingQueueFooterContent? {
        guard let playerIndex, queue.indices.contains(playerIndex) else { return nil }
        let remainingTracks = queue[(playerIndex + 1)...]
        // The footer shows only when songs follow the last listed one.
        guard remainingTracks.count > max(upcomingLimit, 0) else { return nil }
        let totalSeconds = remainingTracks.reduce(0.0) { $0 + ($1.durationInSeconds ?? 0) }
        return NowPlayingQueueFooterContent(
            remainingCount: remainingTracks.count,
            totalMinutes: Int((totalSeconds / 60).rounded()),
        )
    }
}
