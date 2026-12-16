//
//  PlaybackQueue.swift
//  MuseAmpPlayerKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

enum RewindResult {
    case restart
    case previous(PlayerItem)
}

struct PlaybackQueue {
    // MARK: - Authoritative State

    /// Canonical insertion-order list of all items in the queue.
    private(set) var items: [PlayerItem] = []

    /// Index into `effectiveOrder` pointing at the currently playing item.
    /// `nil` means nothing is playing.
    private(set) var currentIndex: Int?

    /// Canonical indices that have already been played, in play order (for history).
    private(set) var playedIndices: [Int] = []

    /// When shuffled, a permutation of canonical indices defining play order.
    var shufflePermutation: [Int] = []

    private(set) var shuffled: Bool = false
    var repeatMode: RepeatMode = .off

    // MARK: - Derived

    /// The current play order as indices into `items`.
    var effectiveOrder: [Int] {
        shuffled ? shufflePermutation : Array(0 ..< items.count)
    }

    /// The position in `items` of the currently playing item.
    var currentCanonicalIndex: Int? {
        guard let ci = currentIndex else { return nil }
        let order = effectiveOrder
        guard ci >= 0, ci < order.count else { return nil }
        return order[ci]
    }

    /// The currently playing item.
    var nowPlaying: PlayerItem? {
        currentCanonicalIndex.map { items[$0] }
    }

    /// Items that have already been played, in play order.
    var history: [PlayerItem] {
        playedIndices.map { items[$0] }
    }

    /// Items coming up after the current one, in play order.
    var upcoming: [PlayerItem] {
        guard let ci = currentIndex else { return [] }
        let order = effectiveOrder
        guard ci + 1 < order.count else { return [] }
        return order[(ci + 1)...].map { items[$0] }
    }

    // MARK: - Load / Clear

    /// Load a fresh queue. A non-nil `startIndex` means the caller picked a
    /// specific track: it plays first even when shuffling. A nil `startIndex`
    /// means no specific track was chosen: shuffle produces a fully random
    /// order (first track included), non-shuffle starts at the first item.
    mutating func load(items: [PlayerItem], startIndex: Int?, shuffle: Bool) {
        guard !items.isEmpty else {
            clear()
            return
        }

        self.items = items
        playedIndices = []

        let clampedStart = startIndex.map { min(max($0, 0), items.count - 1) }

        if shuffle {
            shuffled = true
            generateShufflePermutation(pinningCurrent: clampedStart)
            currentIndex = 0
        } else {
            shuffled = false
            shufflePermutation = []
            currentIndex = clampedStart ?? 0
        }
    }

    mutating func restore(
        items: [PlayerItem],
        currentIndex: Int,
        shuffled: Bool,
        repeatMode: RepeatMode,
    ) {
        guard !items.isEmpty else {
            clear()
            self.repeatMode = repeatMode
            return
        }

        self.items = items
        self.repeatMode = repeatMode
        let clampedCurrentIndex = min(max(currentIndex, 0), items.count - 1)
        playedIndices = clampedCurrentIndex > 0 ? Array(0 ..< clampedCurrentIndex) : []
        self.shuffled = shuffled
        shufflePermutation = shuffled ? Array(0 ..< items.count) : []
        self.currentIndex = clampedCurrentIndex
    }

    mutating func clear() {
        items = []
        currentIndex = nil
        playedIndices = []
        shufflePermutation = []
        shuffled = false
    }

    // MARK: - Navigation

    /// Moves to the item after the current one. On the last item it wraps to
    /// the start when `repeatMode` is `.queue` or `wrapsAtEnd` is true.
    /// Returns nil, and leaves the queue as it was, when there is nothing to
    /// move to: the caller decides what the end of the queue means.
    mutating func advance(wrapsAtEnd: Bool = false) -> PlayerItem? {
        guard let ci = currentIndex else { return nil }

        let order = effectiveOrder
        let nextIndex = ci + 1

        if nextIndex < order.count {
            playedIndices.append(order[ci])
            currentIndex = nextIndex
            return nowPlaying
        }

        guard repeatMode == .queue || wrapsAtEnd else {
            return nil
        }
        wrapToStart()
        return nowPlaying
    }

    /// Whether `advance(wrapsAtEnd:)` would move to an item other than the
    /// current one. A wrap counts the items passed over when playback started
    /// mid-list, and never lands on the current item when there are others.
    func canAdvanceToAnotherItem(wrapsAtEnd: Bool) -> Bool {
        guard let ci = currentIndex else { return false }
        if ci + 1 < effectiveOrder.count {
            return true
        }
        return (repeatMode == .queue || wrapsAtEnd) && items.count > 1
    }

    mutating func rewind(currentTime: TimeInterval) -> RewindResult {
        guard let ci = currentIndex else { return .restart }

        if currentTime > 3.0 {
            return .restart
        }

        let order = effectiveOrder
        guard let lastPlayed = playedIndices.popLast() else {
            guard repeatMode == .queue,
                  let targetPosition = order.indices.last
            else {
                return .restart
            }

            playedIndices = targetPosition > 0 ? Array(order.prefix(targetPosition)) : []
            currentIndex = targetPosition
            return .previous(items[order[targetPosition]])
        }

        // Move current back to upcoming by decrementing currentIndex
        if ci < order.count, let targetPos = order.firstIndex(of: lastPlayed) {
            currentIndex = targetPos
            return .previous(items[lastPlayed])
        }

        // Fallback: insert at current position
        if shuffled {
            shufflePermutation.insert(lastPlayed, at: ci)
            // currentIndex stays the same, now pointing at the restored item
        }
        return .previous(items[lastPlayed])
    }

    mutating func skip(to upcomingIndex: Int) -> PlayerItem? {
        guard let ci = currentIndex else { return nil }

        let actualIndex = ci + 1 + upcomingIndex
        let order = effectiveOrder
        guard actualIndex >= 0, actualIndex < order.count else { return nil }

        playedIndices.append(contentsOf: order[ci ..< actualIndex])

        currentIndex = actualIndex
        return nowPlaying
    }

    /// Jumps to a position in `snapshot().orderedItems` (history, then the
    /// current item, then upcoming), the indexing the queue UI shows. This is
    /// not a position in `effectiveOrder`: a queue started mid-list keeps the
    /// earlier items in `items` without showing them as history.
    mutating func jump(to queueIndex: Int) -> PlayerItem? {
        guard currentIndex != nil, queueIndex >= 0 else {
            return nil
        }

        let historyCount = playedIndices.count
        if queueIndex == historyCount {
            return nowPlaying
        }
        if queueIndex > historyCount {
            return skip(to: queueIndex - historyCount - 1)
        }

        let targetCanonical = playedIndices[queueIndex]
        guard let targetPosition = effectiveOrder.firstIndex(of: targetCanonical) else {
            return nil
        }
        playedIndices = Array(playedIndices.prefix(queueIndex))
        currentIndex = targetPosition
        return nowPlaying
    }

    // MARK: - Queue Editing (indices refer to upcoming view)

    mutating func playNext(_ item: PlayerItem) {
        insert(item, at: 0)
    }

    mutating func playNext(_ items: [PlayerItem]) {
        for (offset, item) in items.enumerated() {
            insert(item, at: offset)
        }
    }

    mutating func append(_ item: PlayerItem) {
        let canonicalIndex = items.count
        items.append(item)
        if shuffled {
            shufflePermutation.append(canonicalIndex)
        }
    }

    mutating func append(_ items: [PlayerItem]) {
        for item in items {
            append(item)
        }
    }

    mutating func insert(_ item: PlayerItem, at upcomingIndex: Int) {
        let canonicalIndex = items.count
        items.append(item)

        if shuffled {
            shufflePermutation.insert(canonicalIndex, at: insertionPosition(forUpcomingIndex: upcomingIndex))
            return
        }

        // Unshuffled, canonical order is play order: move the appended item into place.
        let targetCanonical = (currentIndex ?? -1) + 1 + upcomingIndex
        let clampedTarget = min(max(targetCanonical, 0), items.count - 1)
        if clampedTarget != canonicalIndex {
            let removed = items.removeLast()
            items.insert(removed, at: clampedTarget)
            adjustPlayedIndicesAfterInsert(at: clampedTarget)
            if let ci = currentIndex, clampedTarget <= ci {
                currentIndex = ci + 1
            }
        }
    }

    @discardableResult
    mutating func remove(at upcomingIndex: Int) -> PlayerItem? {
        guard let ci = currentIndex else { return nil }

        let order = effectiveOrder
        let effectiveIndex = ci + 1 + upcomingIndex
        guard effectiveIndex >= 0, effectiveIndex < order.count else { return nil }

        let canonicalIndex = order[effectiveIndex]
        let item = items[canonicalIndex]

        removeCanonicalIndex(canonicalIndex)
        return item
    }

    @discardableResult
    mutating func remove(id: String) -> PlayerItem? {
        guard let canonicalIndex = items.firstIndex(where: { $0.id == id }) else { return nil }

        // Don't remove the currently playing item via this method
        if let ci = currentIndex {
            let order = effectiveOrder
            if ci < order.count, order[ci] == canonicalIndex {
                return nil
            }
        }

        let item = items[canonicalIndex]
        removeCanonicalIndex(canonicalIndex)
        return item
    }

    /// Removes every item but the current one that matches, wherever it is:
    /// played, upcoming, or passed over because playback started mid-list
    /// (a wrap to the start would reach those). Returns the removed items.
    @discardableResult
    mutating func removeAll(where shouldRemove: (PlayerItem) -> Bool) -> [PlayerItem] {
        let currentCanonical = currentCanonicalIndex
        let targets = items.indices.filter { $0 != currentCanonical && shouldRemove(items[$0]) }
        let removed = targets.map { items[$0] }
        for canonicalIndex in targets.reversed() {
            removeCanonicalIndex(canonicalIndex)
        }
        return removed
    }

    mutating func clearUpcoming() {
        guard let ci = currentIndex else { return }

        if shuffled {
            // Identify canonical indices to keep: played + current
            let keptPermutation = Array(shufflePermutation.prefix(ci + 1))
            let keptCanonical = Set(keptPermutation + playedIndices)

            // Build mapping from old canonical index to new
            var indexMap: [Int: Int] = [:]
            var newItems: [PlayerItem] = []
            for (oldIdx, item) in items.enumerated() {
                if keptCanonical.contains(oldIdx) {
                    indexMap[oldIdx] = newItems.count
                    newItems.append(item)
                }
            }

            items = newItems
            shufflePermutation = keptPermutation.compactMap { indexMap[$0] }
            playedIndices = playedIndices.compactMap { indexMap[$0] }
            // currentIndex stays the same position in the permutation
        } else {
            let keepCount = ci + 1
            if keepCount < items.count {
                items.removeSubrange(keepCount...)
            }
        }
    }

    mutating func replaceAll(items: [PlayerItem], startIndex: Int) {
        guard !items.isEmpty else {
            self.items = []
            currentIndex = nil
            playedIndices = []
            shufflePermutation = []
            return
        }
        load(items: items, startIndex: startIndex, shuffle: shuffled)
    }

    // MARK: - Modes

    mutating func setShuffle(_ enabled: Bool) {
        guard enabled != shuffled else { return }

        if enabled {
            let currentCanonical: Int? = if let ci = currentIndex, ci < items.count {
                ci // In non-shuffled mode, effectiveOrder index == canonical index
            } else {
                nil
            }
            shuffled = true
            generateShufflePermutation(pinningCurrent: currentCanonical)
            // The pinned item is placed right after playedIndices in the permutation
            currentIndex = currentCanonical != nil ? playedIndices.count : nil
        } else {
            // Read current canonical index from the shuffle permutation BEFORE clearing
            guard let ci = currentIndex, ci < shufflePermutation.count else {
                shuffled = false
                shufflePermutation = []
                currentIndex = nil
                return
            }
            let currentCanonical = shufflePermutation[ci]
            shuffled = false
            shufflePermutation = []
            currentIndex = currentCanonical
        }
    }

    // MARK: - Snapshot

    func snapshot() -> QueueSnapshot {
        QueueSnapshot(
            history: history,
            nowPlaying: nowPlaying,
            upcoming: upcoming,
            shuffled: shuffled,
            repeatMode: repeatMode,
        )
    }

    // MARK: - Private Helpers

    /// Starts the queue over. A shuffled queue gets a fresh order, which never
    /// begins with the item that was just playing unless it is the only one.
    private mutating func wrapToStart() {
        let finishedCanonical = currentCanonicalIndex
        playedIndices = []
        if shuffled {
            generateShufflePermutation(pinningCurrent: nil)
            if let finishedCanonical,
               shufflePermutation.count > 1,
               shufflePermutation[0] == finishedCanonical
            {
                shufflePermutation.swapAt(0, Int.random(in: 1 ..< shufflePermutation.count))
            }
        }
        currentIndex = 0
    }

    /// Generate a shuffle permutation of canonical indices.
    /// If `pinningCurrent` is non-nil, that canonical index is placed first
    /// after `playedIndices` and the rest are shuffled after it.
    mutating func generateShufflePermutation(pinningCurrent: Int?) {
        let playedSet = Set(playedIndices)
        var indices = (0 ..< items.count).filter { !playedSet.contains($0) && $0 != pinningCurrent }
        indices.shuffle()

        if let pinned = pinningCurrent {
            indices.insert(pinned, at: 0)
        }

        shufflePermutation = playedIndices + indices
    }

    private mutating func removeCanonicalIndex(_ canonicalIndex: Int) {
        items.remove(at: canonicalIndex)

        playedIndices = Self.removingAndShifting(playedIndices, removing: canonicalIndex)

        if shuffled {
            // currentIndex is a position into the permutation; removing an
            // entry at an earlier position must shift it down or every later
            // lookup points one past the real current item.
            let removedPosition = shufflePermutation.firstIndex(of: canonicalIndex)
            shufflePermutation = Self.removingAndShifting(shufflePermutation, removing: canonicalIndex)
            if let ci = currentIndex {
                if let removedPosition, removedPosition < ci {
                    currentIndex = ci - 1
                }
                if let adjusted = currentIndex, adjusted >= shufflePermutation.count {
                    currentIndex = shufflePermutation.isEmpty ? nil : shufflePermutation.count - 1
                }
            }
        } else {
            if let ci = currentIndex, canonicalIndex < ci {
                currentIndex = ci - 1
            } else if let ci = currentIndex, canonicalIndex == ci, ci >= items.count {
                // Removing the current item is not reachable via upcoming removal. If it happens,
                // currentIndex stays put (now the next item) and is clamped only when it fell off the end.
                currentIndex = items.isEmpty ? nil : items.count - 1
            }
        }
    }

    private func insertionPosition(forUpcomingIndex upcomingIndex: Int) -> Int {
        guard let ci = currentIndex else { return shufflePermutation.count }
        return min(ci + 1 + upcomingIndex, shufflePermutation.count)
    }

    private mutating func adjustPlayedIndicesAfterInsert(at insertedIndex: Int) {
        playedIndices = playedIndices.map { idx in
            idx >= insertedIndex ? idx + 1 : idx
        }
    }

    private static func removingAndShifting(_ indices: [Int], removing target: Int) -> [Int] {
        indices.compactMap { idx in
            guard idx != target else { return nil }
            return idx > target ? idx - 1 : idx
        }
    }
}
