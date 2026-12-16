//
//  DownloadManager+Queue.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Digger
import Foundation
import MuseAmpDatabaseKit

// MARK: - Processing Queue

extension DownloadManager {
    var activeCount: Int {
        tasks.values.count(where: { $0.state == .resolving || $0.state == .downloading })
    }

    var hasExecutingTasks: Bool {
        tasks.values.contains {
            $0.state == .resolving || $0.state == .downloading || $0.state == .finalizing
        }
    }

    func processNextIfNeeded() {
        guard !isPausedAll else { return }
        updateDeferredStatesForPendingTasks()
        if activeCount == 0 {
            syncDiggerConcurrencyIfNeeded()
        }
        while activeCount < maxConcurrent {
            guard let nextKey = nextStartableTaskID else {
                return
            }
            startResolving(trackID: nextKey)
        }
    }

    /// The waiting task to start next: the earliest queued among those the
    /// network allows, so downloads start in the order the list shows.
    var nextStartableTaskID: String? {
        tasks.values
            .filter { $0.state == .waiting && !shouldDeferForNetwork(trackID: $0.trackID) }
            .min { $0.queueOrder < $1.queueOrder }?
            .trackID
    }

    func startResolving(trackID: String) {
        guard let task = tasks[trackID] else {
            AppLog.warning(self, "startResolving: task not found for trackID=\(trackID)")
            return
        }

        // URL already resolved (e.g. resuming after pause-during-resolve) — skip API call
        if let url = task.url {
            tasks[trackID]?.state = .downloading
            persistRecord(trackID: trackID, state: .downloading, sourceURL: url.absoluteString)
            publishSnapshot()
            if diggerStartedURLs.contains(url) {
                DiggerManager.shared.startTask(for: url)
            } else if let task = tasks[trackID] {
                startDiggerDownload(for: task)
            }
            return
        }

        tasks[trackID]?.state = .resolving
        persistRecord(trackID: trackID, state: .resolving)
        publishSnapshot()

        Task { [weak self] in
            guard let self else { return }
            do {
                let info = try await apiClient.playback(id: trackID)
                guard let url = URL(string: info.playbackURL) else {
                    AppLog.error(self, "Invalid playback URL for trackID=\(trackID): \(info.playbackURL)")
                    failTask(trackID: trackID, error: "Invalid playback URL")
                    return
                }
                tasks[trackID]?.url = url

                if isPausedAll {
                    tasks[trackID]?.state = .paused
                    persistRecord(trackID: trackID, state: .queued, sourceURL: url.absoluteString)
                    publishSnapshot()
                    return
                }

                if shouldDeferForNetwork(trackID: trackID) {
                    tasks[trackID]?.state = .waitingForNetwork
                    persistRecord(trackID: trackID, state: .waitingForNetwork, sourceURL: url.absoluteString)
                    publishSnapshot()
                    return
                }

                tasks[trackID]?.state = .downloading
                persistRecord(trackID: trackID, state: .downloading, sourceURL: url.absoluteString)
                publishSnapshot()
                if let task = tasks[trackID] {
                    startDiggerDownload(for: task)
                }
            } catch {
                AppLog.error(
                    self, "API playback failed for trackID=\(trackID): \(error.localizedDescription)",
                )
                failTask(trackID: trackID, error: error.localizedDescription)
            }
        }
    }

    func failTask(trackID: String, error: String) {
        AppLog.error(self, "failTask trackID=\(trackID), error=\(error)")
        tasks[trackID]?.markFailed(error: error)
        persistRecord(trackID: trackID, state: .failed, lastError: error)
        publishSnapshot()
        processNextIfNeeded()
    }

    func rehydrateQueuedRecord(_ record: DownloadJob) {
        let trackID = record.trackID
        guard tasks[trackID] == nil else {
            return
        }
        let destPath = record.targetRelativePath.isEmpty
            ? paths.inferredRelativePath(for: trackID, albumID: record.albumID)
            : record.targetRelativePath

        if destPath != record.targetRelativePath {
            downloadStore.upsert(record.updating(targetRelativePath: destPath))
        }

        tasks[trackID] = makeTask(
            from: record,
            destPath: destPath,
            artworkURL: apiClient.mediaURL(from: record.artworkURL, width: 600, height: 600),
            state: record.status == .waitingForNetwork ? .waitingForNetwork : .waiting,
        )
    }

    func rehydrateFailedRecord(_ record: DownloadJob) {
        let trackID = record.trackID
        guard tasks[trackID] == nil else { return }
        tasks[trackID] = makeTask(
            from: record,
            artworkURL: apiClient.mediaURL(from: record.artworkURL, width: 600, height: 600),
            state: .failed,
            lastError: record.errorMessage,
        )
    }

    func rehydrateFinalizingRecord(_ record: DownloadJob) {
        let trackID = record.trackID
        guard tasks[trackID] == nil else {
            return
        }
        let finalURL = paths.absoluteAudioURL(for: record.targetRelativePath)
        let tmpURL = Self.finalizingURL(for: finalURL)
        let fileURL = FileManager.default.fileExists(atPath: tmpURL.path) ? tmpURL : finalURL
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            AppLog.warning(
                self, "rehydrateFinalizingRecord missing file for trackID=\(trackID), requeuing",
            )
            let queuedRecord = record.updating(clearSourceURL: true, status: .queued, progress: 0)
            downloadStore.upsert(queuedRecord)
            rehydrateQueuedRecord(queuedRecord)
            return
        }

        tasks[trackID] = makeTask(
            from: record,
            artworkURL: apiClient.mediaURL(from: record.artworkURL, width: 600, height: 600),
            state: .finalizing,
            progress: 1,
        )
        startFinalizing(trackID: trackID, fileURL: fileURL)
    }
}
