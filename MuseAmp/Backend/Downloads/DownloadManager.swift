//
//  DownloadManager.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import Digger
import Foundation
import MuseAmpDatabaseKit

nonisolated struct SongDownloadRequest {
    let trackID: String
    let albumID: String
    let title: String
    let artistName: String
    let albumName: String?
    let artworkURL: URL?
}

nonisolated struct ActiveDownloadTask: Identifiable, Equatable {
    let id: String
    let trackID: String
    let albumID: String
    var url: URL?
    let title: String
    let artistName: String
    let albumName: String?
    let artworkURL: URL?
    let destinationRelativePath: String
    var progress: Double
    var speed: Int64
    var retryCount: Int
    var state: State
    var lastError: String?
    let queueOrder: Int

    mutating func markFailed(error: String? = nil) {
        state = .failed
        progress = 0
        speed = 0
        lastError = error
    }

    enum State: Equatable {
        case waiting
        case waitingForNetwork
        case resolving
        case downloading
        case finalizing
        case paused
        case failed
    }
}

@MainActor
final class DownloadManager {
    let paths: LibraryPaths
    let databaseManager: DatabaseManager
    let downloadStore: DownloadStore
    let apiClient: APIClient
    let lyricsCacheStore: LyricsCacheStore
    let networkMonitor: NetworkMonitor
    let screenAwakeHandler: @MainActor (Bool) -> Void

    let tasksPublisher = CurrentValueSubject<[ActiveDownloadTask], Never>([])
    var isPausedAll = false
    var isPausedForNetwork: Bool {
        !networkMonitor.isWiFi
    }

    var maxConcurrent: Int {
        AppPreferences.maxConcurrentDownloads
    }

    var tasks: [String: ActiveDownloadTask] = [:]
    var nextQueueOrder = 0
    var hasMarkedDownloading: Set<URL> = []
    var diggerStartedURLs: Set<URL> = []

    var cellularAllowedTrackIDs: Set<String> = []
    var cancellables: Set<AnyCancellable> = []
    var isKeepingScreenAwake = false

    var lastProgressPublishDate: Date = .distantPast
    var pendingProgressPublish: DispatchWorkItem?

    init(
        paths: LibraryPaths,
        databaseManager: DatabaseManager,
        downloadStore: DownloadStore,
        apiClient: APIClient,
        lyricsCacheStore: LyricsCacheStore,
        networkMonitor: NetworkMonitor,
        screenAwakeHandler: @escaping @MainActor (Bool) -> Void,
    ) {
        self.paths = paths
        self.databaseManager = databaseManager
        self.downloadStore = downloadStore
        self.apiClient = apiClient
        self.lyricsCacheStore = lyricsCacheStore
        self.networkMonitor = networkMonitor
        self.screenAwakeHandler = screenAwakeHandler

        DiggerManager.shared.logLevel = .none
        DiggerLogging.handler = { message, _, _, _ in
            AppLog.verbose("Digger", message)
        }
        DiggerManager.shared.maxConcurrentTasksCount = maxConcurrent

        observeNetworkChanges()
        observeConcurrencyChanges()
    }

    func reconcileOnLaunch() {
        let active = downloadStore.activeRecords()
        if !active.isEmpty {
            AppLog.info(self, "Reconciling active downloads on launch count=\(active.count)")
        }
        for record in active {
            switch record.status {
            case .downloading, .resolving:
                AppLog.info(
                    self,
                    "Record \(record.trackID) was in status \(record.status), rehydrating as waiting (interrupted)",
                )
                let queuedRecord = record.updating(clearSourceURL: true, status: .queued)
                downloadStore.upsert(queuedRecord)
                rehydrateQueuedRecord(queuedRecord)
            case .waitingForNetwork:
                AppLog.info(self, "Record \(record.trackID) was waiting for network, rehydrating")
                rehydrateQueuedRecord(record)
            case .finalizing:
                AppLog.info(self, "Record \(record.trackID) was finalizing, resuming finalization")
                rehydrateFinalizingRecord(record)
            case .queued:
                AppLog.info(self, "Record \(record.trackID) was queued, rehydrating to waiting")
                rehydrateQueuedRecord(record)
            case .failed:
                break
            }
        }

        let failed = downloadStore.failedRecords()
        for record in failed {
            rehydrateFailedRecord(record)
        }

        publishSnapshot()
        processNextIfNeeded()
    }

    // MARK: - Public API

    struct SubmitResult {
        var queued: Int = 0
        var skipped: Int = 0
    }

    @discardableResult
    func submitRequests(_ requests: [SongDownloadRequest]) -> SubmitResult {
        var result = SubmitResult()

        for request in requests {
            if tasks[request.trackID] != nil {
                result.skipped += 1
                continue
            }

            if downloadStore.isDownloaded(trackID: request.trackID) {
                AppLog.info(self, "submitRequests already downloaded trackID=\(request.trackID)")
                result.skipped += 1
                continue
            }

            if let existingRecord = downloadStore.record(trackID: request.trackID) {
                if existingRecord.status == .failed {
                    AppLog.warning(self, "submitRequests removing failed record trackID=\(request.trackID)")
                    downloadStore.deleteRecords(trackIDs: [request.trackID])
                } else {
                    result.skipped += 1
                    continue
                }
            }

            let destPath = paths.inferredRelativePath(for: request.trackID, albumID: request.albumID)

            let job = DownloadJob(
                jobID: UUID().uuidString,
                trackID: request.trackID,
                albumID: request.albumID,
                targetRelativePath: destPath,
                title: request.title,
                artistName: request.artistName,
                albumTitle: request.albumName,
                artworkURL: request.artworkURL?.absoluteString,
                status: .queued,
                progress: 0,
            )
            downloadStore.upsert(job)

            tasks[request.trackID] = makeTask(
                from: job,
                albumID: request.albumID,
                artworkURL: request.artworkURL,
                state: .waiting,
            )
            updateDeferredState(for: request.trackID)
            result.queued += 1
        }

        AppLog.info(self, "submitRequests result queued=\(result.queued) skipped=\(result.skipped)")
        publishSnapshot()
        processNextIfNeeded()
        return result
    }

    func pauseAll() {
        isPausedAll = true
        var affectedCount = 0
        for key in tasks.keys where tasks[key]?.state == .downloading {
            tasks[key]?.state = .paused
            tasks[key]?.speed = 0
            affectedCount += 1
        }
        AppLog.info(self, "Paused \(affectedCount) downloading tasks")
        DiggerManager.shared.stopAllTasks()
        publishSnapshot()
    }

    func resumeAll() {
        isPausedAll = false
        var resumedCount = 0
        for key in tasks.keys where tasks[key]?.state == .paused {
            tasks[key]?.state = .waiting
            resumedCount += 1
        }
        AppLog.info(self, "Resumed \(resumedCount) paused tasks")
        publishSnapshot()
        processNextIfNeeded()
    }

    func retryFailed(trackID: String) {
        retryFailed(trackIDs: [trackID])
    }

    /// Retries every failed task named, then publishes once (review-p4 L4).
    func retryFailed(trackIDs: [String]) {
        var retried = 0
        for trackID in trackIDs {
            guard var task = tasks[trackID], task.state == .failed else { continue }
            AppLog.info(self, "retryFailed trackID=\(trackID)")
            cleanupLocalAudioArtifacts(for: task)
            clearDiggerTracking(for: task.url)
            task.state = .waiting
            task.url = nil
            task.progress = 0
            task.speed = 0
            task.retryCount += 1
            tasks[trackID] = task
            persistRecord(trackID: trackID, state: .queued, retryCount: task.retryCount)
            retried += 1
        }
        guard retried > 0 else { return }
        publishSnapshot()
        processNextIfNeeded()
    }

    func cancelTask(trackID: String) {
        guard let task = tasks[trackID] else { return }
        AppLog.info(self, "cancelTask trackID=\(trackID) state=\(task.state)")
        if let url = task.url {
            // Digger's stopTask only suspends the URLSession task; a suspended
            // seed would wedge a later re-download of the same URL. Cancel for
            // real so the seed is torn down.
            DiggerManager.shared.cancelTask(for: url)
            clearDiggerTracking(for: url)
        }
        cleanupLocalAudioArtifacts(for: task)
        cellularAllowedTrackIDs.remove(trackID)
        tasks.removeValue(forKey: trackID)
        downloadStore.deleteRecords(trackIDs: [trackID])
        publishSnapshot()
        processNextIfNeeded()
    }

    func cancelAllTasks() {
        let trackIDs = Array(tasks.keys)
        for trackID in trackIDs {
            cancelTask(trackID: trackID)
        }
    }

    func allowCellularDownload(trackID: String) {
        allowCellularDownloads(trackIDs: [trackID])
    }

    /// Lets every task named use cellular, then publishes once (L4).
    func allowCellularDownloads(trackIDs: [String]) {
        guard !trackIDs.isEmpty else { return }
        cellularAllowedTrackIDs.formUnion(trackIDs)
        guard networkMonitor.connectionType == .cellular, !isPausedAll else { return }

        for trackID in trackIDs {
            if let task = tasks[trackID], task.state == .waitingForNetwork {
                tasks[trackID]?.state = .waiting
                persistRecord(trackID: trackID, state: .queued)
                AppLog.info(self, "Allowing cellular download trackID=\(trackID)")
            }
        }
        publishSnapshot()
        processNextIfNeeded()
    }

    func makeTask(
        from record: DownloadJob,
        destPath: String? = nil,
        albumID: String? = nil,
        artworkURL: URL?,
        state: ActiveDownloadTask.State,
        progress: Double = 0,
        lastError: String? = nil,
    ) -> ActiveDownloadTask {
        let resolvedDestPath = destPath ?? record.targetRelativePath
        return ActiveDownloadTask(
            id: record.jobID,
            trackID: record.trackID,
            albumID: albumID ?? (resolvedDestPath as NSString).deletingLastPathComponent,
            title: record.title,
            artistName: record.artistName,
            albumName: record.albumTitle,
            artworkURL: artworkURL,
            destinationRelativePath: resolvedDestPath,
            progress: progress,
            speed: 0,
            retryCount: record.retryCount,
            state: state,
            lastError: lastError,
            queueOrder: allocateQueueOrder(),
        )
    }

    func clearDiggerTracking(for url: URL?) {
        guard let url else { return }
        hasMarkedDownloading.remove(url)
        diggerStartedURLs.remove(url)
    }
}

extension DownloadJob {
    nonisolated func updating(
        targetRelativePath: String? = nil,
        clearSourceURL: Bool = false,
        status: DownloadJobStatus? = nil,
        progress: Double? = nil,
    ) -> DownloadJob {
        DownloadJob(
            jobID: jobID,
            trackID: trackID,
            albumID: albumID,
            targetRelativePath: targetRelativePath ?? self.targetRelativePath,
            sourceURL: clearSourceURL ? nil : sourceURL,
            title: title,
            artistName: artistName,
            albumTitle: albumTitle,
            artworkURL: artworkURL,
            status: status ?? self.status,
            progress: progress ?? self.progress,
            retryCount: retryCount,
            errorMessage: errorMessage,
            createdAt: createdAt,
            updatedAt: Date(),
        )
    }
}
