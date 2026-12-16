//
//  DatabaseManager+BrowseMaintenance.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Points of the background pass where a test can stop it.
enum BrowseMaintenancePhase: Equatable, Sendable {
    case afterRebuild
    case afterReset
    case afterBatch(Int)
    case afterCredits
    case afterAggregates
    case beforeReady
}

/// Runs the background pass once, a moment after the last write that asked
/// for it.
final class BrowseMaintenanceScheduler: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: DispatchWorkItem?

    func schedule(after delay: TimeInterval, _ work: @escaping @Sendable () -> Void) {
        let item = DispatchWorkItem(block: work)
        lock.lock()
        pending?.cancel()
        pending = item
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: item)
    }
}

public extension DatabaseManager {
    /// Brings the browse index up to date: rebuilds a recreated index from
    /// the audio files, empties the derived tables after an older build
    /// wrote to the file, computes keys for rows that are behind (in
    /// batches of 500, each its own transaction, so a kill loses at most one
    /// batch), parses ambiguous credits again, recomputes albums and
    /// artists, and deletes orphans. Idempotent and cheap when nothing is
    /// due. Call it after launch, off the main thread.
    @DatabaseActor
    func maintainBrowseIndexIfNeeded() async throws {
        // One pass at a time: the pass yields between batches, so a second
        // caller waits for the running one, then runs its own check.
        while let running = browseMaintenanceTask {
            _ = try? await running.value
            // Awaiting a finished task does not give up the actor, so its
            // owner may not have cleared the slot yet: clear it here.
            if browseMaintenanceTask == running {
                browseMaintenanceTask = nil
            }
        }
        let task = Task { @DatabaseActor in
            try await runBrowseMaintenance()
        }
        browseMaintenanceTask = task
        defer {
            if browseMaintenanceTask == task {
                browseMaintenanceTask = nil
            }
        }
        try await task.value
    }
}

extension DatabaseManager {
    @DatabaseActor
    private func runBrowseMaintenance() async throws {
        let store = try requireIndexStore()
        guard store.browseEnabled || retryBrowseSetup(store) else {
            return
        }
        let maintainer = {
            var maintainer = store.maintainer
            maintainer.batchSize = browseBatchSize
            return maintainer
        }()
        var didWork = false

        if try store.metaString(BrowseIndexMeta.needsRebuildKey) == "1" {
            browseStatus.set(.building(completed: 0, total: 0))
            _ = try await rebuildIndex(pruneInvalidFiles: false, pruneOrphanCaches: false)
            try store.database.run(transaction: { _ in
                try store.database.delete(fromTable: RecoveredTrackRow.tableName)
                try store.removeMeta(BrowseIndexMeta.needsRebuildKey)
            })
            try browseFaultHook?(.afterRebuild)
            didWork = true
        }

        var state = try BrowseIndexMeta.State(rawValue: store.metaString(BrowseIndexMeta.stateKey) ?? "") ?? .pending
        let version = try store.metaString(BrowseIndexMeta.versionKey)
        let platform = try store.metaString(BrowseIndexMeta.platformKey)
        if state == .pendingFull {
            try store.database.run(transaction: { _ in
                try maintainer.resetAll()
                try store.setMeta(BrowseIndexMeta.State.pending.rawValue, for: BrowseIndexMeta.stateKey)
            })
            state = .pending
            didWork = true
            logger.info("DatabaseManager", "browse index reset after an older build wrote to the file")
            try browseFaultHook?(.afterReset)
        } else if state == .ready, version != String(DatabaseFormat.browseIndexVersion) || platform != BrowseIndexMeta.currentPlatform {
            try store.database.run(transaction: { _ in
                try maintainer.markAllStale()
                try store.setMeta(BrowseIndexMeta.State.pending.rawValue, for: BrowseIndexMeta.stateKey)
            })
            state = .pending
            logger.info("DatabaseManager", "browse keys recomputed version=\(version ?? "nil") platform=\(platform ?? "nil")")
        }

        let creditsPending = try store.metaString(BrowseIndexMeta.creditsPendingKey) == "1"
        let needsRepair = try maintainer.needsRepair()
        guard state != .ready || creditsPending || needsRepair else {
            browseStatus.set(.ready)
            return
        }

        let total = try maintainer.pendingTrackCount()
        let started = Date()
        if state != .ready || total > 0 {
            browseStatus.set(.building(completed: 0, total: total))
        }
        var completed = 0
        var batch = 0
        // Each batch stamps its rows, so this ends; the cap only guards
        // against a write loop that keeps adding stale rows.
        let batchLimit = total / max(maintainer.batchSize, 1) + 1000
        while batch < batchLimit {
            var processed = 0
            try store.database.run(transaction: { _ in
                processed = try maintainer.backfillBatch()
            })
            guard processed > 0 else {
                break
            }
            completed += processed
            didWork = true
            browseStatus.set(.building(completed: completed, total: max(total, completed)))
            try browseFaultHook?(.afterBatch(batch))
            batch += 1
            await Task.yield()
        }

        let fullPass = state != .ready || completed > 0 || needsRepair
        var incremental = BrowseTouch()
        if fullPass || creditsPending {
            store.knownKeysCache.invalidate()
            try store.database.run(transaction: { _ in
                let touch = try maintainer.reevaluateAmbiguousCredits()
                if !fullPass {
                    // Only credits changed: recompute what they name, in
                    // the same transaction, and report what moved.
                    incremental = try maintainer.recomputeReportingChanges(
                        albumIDs: touch.albumIDs,
                        artistKeys: touch.artistKeys,
                    )
                }
                try store.removeMeta(BrowseIndexMeta.creditsPendingKey)
            })
            try browseFaultHook?(.afterCredits)
        }

        if fullPass {
            try store.database.run(transaction: { _ in
                _ = try maintainer.repairOrphans()
                try maintainer.recomputeAlbums(nil)
                try maintainer.recomputeArtists(nil)
            })
            didWork = true
            try browseFaultHook?(.afterAggregates)
        }

        try browseFaultHook?(.beforeReady)
        try store.database.run(transaction: { _ in
            try store.setMeta(BrowseIndexMeta.State.ready.rawValue, for: BrowseIndexMeta.stateKey)
            try store.setMeta(String(DatabaseFormat.browseIndexVersion), for: BrowseIndexMeta.versionKey)
            try store.setMeta(BrowseIndexMeta.currentPlatform, for: BrowseIndexMeta.platformKey)
        })
        browseStatus.set(.ready)
        logger.info("DatabaseManager", "browse index ready rows=\(completed) elapsedMs=\(Int(Date().timeIntervalSince(started) * 1000))")
        if didWork {
            recordChange { $0.isFullReload = true }
            flushChanges()
        } else if !incremental.albumIDs.isEmpty || !incremental.artistKeys.isEmpty {
            recordChange { change in
                change.albumIDs.formUnion(incremental.albumIDs)
                change.artistKeys.formUnion(incremental.artistKeys)
            }
            flushChanges()
        }
    }

    /// Bootstrap left the index on the version 1 path, for a reason other
    /// than damage (a locked or full disk): try the upgrade again now, and
    /// later while it keeps failing.
    @DatabaseActor
    private func retryBrowseSetup(_ store: IndexStore) -> Bool {
        do {
            try store.retryBrowseSetup()
            logger.info("DatabaseManager", "deferred index upgrade done")
            return true
        } catch {
            logger.error("DatabaseManager", "deferred index upgrade failed, next try in \(Int(browseRetryDelay))s error=\(error.localizedDescription)")
            scheduleBrowseMaintenance(after: browseRetryDelay)
            browseRetryDelay = min(browseRetryDelay * 2, 1800)
            return false
        }
    }

    /// Tells the kit that the app wrote or removed artwork cache files of
    /// these tracks, so album and artist covers follow. Cheap when nothing
    /// changed; reports one change otherwise.
    public func artworkCacheDidChange(trackIDs: Set<String>) {
        guard !trackIDs.isEmpty, let store = indexStore, store.browseEnabled else {
            return
        }
        do {
            var touch = BrowseTouch()
            try store.database.run(transaction: { _ in
                touch = try store.maintainer.refreshArtworkFlags(trackIDs: trackIDs)
            })
            guard !touch.albumIDs.isEmpty || !touch.artistKeys.isEmpty else {
                return
            }
            recordChange { change in
                change.albumIDs.formUnion(touch.albumIDs)
                change.artistKeys.formUnion(touch.artistKeys)
            }
            flushChanges()
        } catch {
            logger.error("DatabaseManager", "artworkCacheDidChange failed error=\(error.localizedDescription)")
        }
    }
}

extension DatabaseManager {
    /// Sets the in-memory state from the meta values, without queries over
    /// the tracks, so bootstrap stays fast. The background pass checks the
    /// tables themselves.
    func loadBrowseStatus(from store: IndexStore) {
        guard store.browseEnabled else {
            browseStatus.set(.building(completed: 0, total: 0))
            return
        }
        let state = (try? store.metaString(BrowseIndexMeta.stateKey)) ?? nil
        let version = (try? store.metaString(BrowseIndexMeta.versionKey)) ?? nil
        let platform = (try? store.metaString(BrowseIndexMeta.platformKey)) ?? nil
        let needsRebuild = ((try? store.metaString(BrowseIndexMeta.needsRebuildKey)) ?? nil) == "1"
        let ready = state == BrowseIndexMeta.State.ready.rawValue
            && version == String(DatabaseFormat.browseIndexVersion)
            && platform == BrowseIndexMeta.currentPlatform
            && !needsRebuild
        browseStatus.set(ready ? .ready : .building(completed: 0, total: 0))
    }

    /// Reports what a write changed in the browse index, and schedules the
    /// background pass when ambiguous credits need parsing again.
    func recordBrowseTouch(_ touch: BrowseTouch) {
        if !touch.albumIDs.isEmpty || !touch.artistKeys.isEmpty {
            recordChange { change in
                change.albumIDs.formUnion(touch.albumIDs)
                change.artistKeys.formUnion(touch.artistKeys)
            }
        }
        if touch.knownKeysChanged {
            scheduleBrowseMaintenance()
        }
    }

    /// Runs the background pass one second after the last request.
    func scheduleBrowseMaintenance(after delay: TimeInterval = 1) {
        maintenanceScheduler.schedule(after: delay) { [weak self] in
            Task { @DatabaseActor [weak self] in
                guard let self else { return }
                do {
                    try await maintainBrowseIndexIfNeeded()
                } catch {
                    logger.error("DatabaseManager", "scheduled browse maintenance failed error=\(error.localizedDescription)")
                }
            }
        }
    }
}
