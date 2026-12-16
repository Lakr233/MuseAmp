//
//  LibraryChangeCoalescer.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

@preconcurrency import Combine
import Foundation

/// Collects committed writes into `LibraryChange` batches and delivers them
/// in order on a private serial queue.
///
/// - The first write after a quiet period schedules a delivery `quietDelay`
///   later; later writes join the pending batch.
/// - `flushAtCommandEnd()` delivers at once, unless a change batch is open.
/// - While a change batch is open (`beginBatch` / `endBatch`, nestable),
///   deliveries wait for the outermost batch to end, but never longer than
///   `holdLimit` after the oldest pending write, so a long import still
///   shows progress.
final class LibraryChangeCoalescer: @unchecked Sendable {
    let quietDelay: DispatchTimeInterval
    let holdLimit: DispatchTimeInterval

    private let lock = NSLock()
    private let subject = PassthroughSubject<LibraryChange, Never>()
    private let timerQueue = DispatchQueue(label: "wiki.qaq.MuseAmp.database.change-timer")
    private let deliveryQueue = DispatchQueue(label: "wiki.qaq.MuseAmp.database.change-delivery")

    private var pending: LibraryChange.Pending?
    private var pendingSince: DispatchTime?
    private var batchDepth = 0
    private var timer: DispatchWorkItem?
    private var generation: UInt64 = 0

    init(
        quietDelay: DispatchTimeInterval = .milliseconds(250),
        holdLimit: DispatchTimeInterval = .seconds(2),
    ) {
        self.quietDelay = quietDelay
        self.holdLimit = holdLimit
    }

    var publisher: AnyPublisher<LibraryChange, Never> {
        subject.eraseToAnyPublisher()
    }

    var currentGeneration: UInt64 {
        lock.withLock { generation }
    }

    var isBatchOpen: Bool {
        lock.withLock { batchDepth > 0 }
    }

    /// Records one committed write. Call it after the write succeeded.
    func record(_ mutate: (inout LibraryChange.Pending) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        var batch = pending ?? LibraryChange.Pending()
        mutate(&batch)
        pending = batch
        if pendingSince == nil {
            pendingSince = .now()
        }
        scheduleTimerLocked()
    }

    /// Delivers the pending batch now, unless a change batch is open; then
    /// it is delivered when the batch ends.
    func flushAtCommandEnd() {
        lock.lock()
        defer { lock.unlock() }
        guard batchDepth == 0 else {
            return
        }
        flushLocked()
    }

    func beginBatch() {
        lock.withLock {
            batchDepth += 1
        }
    }

    func endBatch() {
        lock.lock()
        defer { lock.unlock() }
        precondition(batchDepth > 0, "endBatch() without a matching beginBatch()")
        batchDepth -= 1
        if batchDepth == 0 {
            flushLocked()
        }
    }

    private func scheduleTimerLocked() {
        guard timer == nil, pending != nil else {
            return
        }
        let deadline: DispatchTime = if batchDepth > 0, let pendingSince {
            pendingSince + holdLimit
        } else {
            .now() + quietDelay
        }
        let item = DispatchWorkItem { [weak self] in
            self?.timerFired()
        }
        timer = item
        timerQueue.asyncAfter(deadline: deadline, execute: item)
    }

    private func timerFired() {
        lock.lock()
        defer { lock.unlock() }
        timer = nil
        guard pending != nil else {
            return
        }
        if batchDepth > 0, let pendingSince, DispatchTime.now() < pendingSince + holdLimit {
            scheduleTimerLocked()
            return
        }
        flushLocked()
    }

    private func flushLocked() {
        timer?.cancel()
        timer = nil
        guard let batch = pending else {
            return
        }
        pending = nil
        pendingSince = nil
        let change = batch.makeChange(generation: generation)
        let subject = subject
        // Enqueued while the lock is held, so batches arrive in generation
        // order whichever thread flushed them.
        deliveryQueue.async {
            subject.send(change)
        }
    }
}
