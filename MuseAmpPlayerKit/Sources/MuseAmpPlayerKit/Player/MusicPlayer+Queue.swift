//
//  MusicPlayer+Queue.swift
//  MuseAmpPlayerKit
//
//  Created by @Lakr233 on 2026/04/11.
//

public extension MusicPlayer {
    /// Whether `next()` would move to another item, rather than end the queue
    /// or start the only item over.
    var canSkipToAnotherItem: Bool {
        playbackQueue.canAdvanceToAnotherItem(wrapsAtEnd: nextWrapsAtEnd)
    }

    /// Skips to the next item. On the last item it wraps to the start unless
    /// repeat is off: with Repeat One an explicit skip leaves the loop of the
    /// current song, and Repeat One stays on for the song it lands on.
    func next() {
        log(.info, "next requested current=\(describe(item: currentItem))")
        guard !advanceToNext(reason: .userNext, wrapsAtEnd: nextWrapsAtEnd) else {
            return
        }
        if repeatMode == .off {
            log(.info, "next reached end of queue with repeat off")
            finishEndOfQueue()
        } else {
            log(.verbose, "next found no next item repeatMode=\(repeatMode)")
        }
    }

    func previous() {
        log(.info, "previous requested currentTime=\(currentTime) current=\(describe(item: currentItem))")
        let result = playbackQueue.rewind(currentTime: currentTime)
        switch result {
        case .restart:
            log(.verbose, "previous restarting current item")
            Task { await seek(to: 0) }
        case let .previous(item):
            log(.verbose, "previous moving to item=\(describe(item: item))")
            loadAndPlay(item, reason: .userPrevious)
        }
    }

    func skipToQueueIndex(_ index: Int) {
        log(.info, "skipToQueueIndex requested index=\(index)")
        guard let item = playbackQueue.jump(to: index) else {
            log(.warning, "skipToQueueIndex ignored because index=\(index) is unavailable")
            return
        }
        loadAndPlay(item, reason: .userSkip(toIndex: index))
    }

    func playNext(_ item: PlayerItem) {
        playNext([item])
    }

    func playNext(_ items: [PlayerItem]) {
        guard !items.isEmpty else {
            log(.warning, "playNext ignored because items are empty")
            return
        }

        log(.info, "playNext count=\(items.count)")
        playbackQueue.playNext(items)
        preloadNextItem()
        delegate?.musicPlayer(self, didChangeQueue: queue)
        log(.verbose, "queue after playNext \(describe(queue: queue))")
    }

    func addToQueue(_ item: PlayerItem) {
        addToQueue([item])
    }

    func addToQueue(_ items: [PlayerItem]) {
        guard !items.isEmpty else {
            log(.warning, "addToQueue ignored because items are empty")
            return
        }

        log(.info, "addToQueue count=\(items.count)")
        playbackQueue.append(items)
        delegate?.musicPlayer(self, didChangeQueue: queue)
        log(.verbose, "queue after addToQueue \(describe(queue: queue))")
    }

    @discardableResult
    func removeFromQueue(at index: Int) -> PlayerItem? {
        log(.info, "removeFromQueue index=\(index)")
        let removed = playbackQueue.remove(at: index)
        if index == 0 {
            preloadNextItem()
        }
        delegate?.musicPlayer(self, didChangeQueue: queue)
        log(.verbose, "removeFromQueue removed=\(describe(item: removed)) queue=\(describe(queue: queue))")
        return removed
    }

    func removeFromQueue(id: String) {
        log(.info, "removeFromQueue id=\(id)")
        _ = playbackQueue.remove(id: id)
        preloadNextItem()
        delegate?.musicPlayer(self, didChangeQueue: queue)
        log(.verbose, "queue after removeFromQueue id=\(id) \(describe(queue: queue))")
    }

    /// Removes every item but the current one for which `shouldRemove` is
    /// true: played, upcoming, and those passed over when playback started
    /// mid-list. Returns how many were removed.
    @discardableResult
    func removeFromQueue(where shouldRemove: (PlayerItem) -> Bool) -> Int {
        let removed = playbackQueue.removeAll(where: shouldRemove)
        guard !removed.isEmpty else {
            return 0
        }
        log(.info, "removeFromQueue matching count=\(removed.count)")
        preloadNextItem()
        delegate?.musicPlayer(self, didChangeQueue: queue)
        log(.verbose, "queue after removeFromQueue matching \(describe(queue: queue))")
        return removed.count
    }

    func replaceUpcomingQueue(_ items: [PlayerItem]) {
        log(.info, "replaceUpcomingQueue count=\(items.count)")
        playbackQueue.clearUpcoming()
        playbackQueue.append(items)
        preloadNextItem()
        delegate?.musicPlayer(self, didChangeQueue: queue)
        log(.verbose, "queue after replaceUpcomingQueue \(describe(queue: queue))")
    }
}

extension MusicPlayer {
    /// An explicit Next wraps to the start whenever repeat is on.
    var nextWrapsAtEnd: Bool {
        repeatMode != .off
    }
}
