//
//  LibraryBackupFlagQueue.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

/// The one path for every change of a library's backup flags in the
/// process (`LibraryPaths.applyBackupExclusion(includingSongs:)`), from any
/// thread: changes run one at a time, never two at once. A change asked for
/// while an older one of the same library still waits for its turn replaces
/// that one, so the flags always end as the change asked for last.
final class LibraryBackupFlagQueue: @unchecked Sendable {
    enum Outcome: Equatable {
        /// The change ran; whether every flag was written and held.
        case done(Bool)
        /// A newer change of the same library was asked for before this
        /// one's turn came; that one sets the flags.
        case superseded
    }

    private let queue = DispatchQueue(label: "wiki.qaq.museamp.library-backup-flags")
    private let onQueue = DispatchSpecificKey<Bool>()
    private let lock = NSLock()
    /// The number of the change asked for last, by library. Guarded by `lock`.
    private var latestRequest: [String: UInt64] = [:]

    init() {
        queue.setSpecific(key: onQueue, value: true)
    }

    /// Waits for its turn, then runs `body` with the change's number unless
    /// a newer change of `library` was asked for meanwhile.
    func change(library: String, _ body: (_ request: UInt64) -> Bool) -> Outcome {
        let request = lock.withLock {
            let next = latestRequest[library, default: 0] &+ 1
            latestRequest[library] = next
            return next
        }
        return inTurn {
            guard isLatest(request, of: library) else {
                return .superseded
            }
            return .done(body(request))
        }
    }

    /// Runs `body` in turn after `delay`, unless a newer change of `library`
    /// than `request` was asked for by then: a check of the flags that
    /// change wrote.
    func later(library: String, request: UInt64, after delay: TimeInterval, _ body: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            guard isLatest(request, of: library) else {
                return
            }
            body()
        }
    }

    /// Runs `body` in turn with the changes, replacing none: a single flag,
    /// or a read that must not land in the middle of a change.
    func inTurn<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: onQueue) == true {
            return try body()
        }
        return try queue.sync(execute: body)
    }

    /// How many changes of `library` were asked for so far.
    func requestCount(library: String) -> UInt64 {
        lock.withLock { latestRequest[library, default: 0] }
    }

    private func isLatest(_ request: UInt64, of library: String) -> Bool {
        lock.withLock { latestRequest[library] == request }
    }
}
