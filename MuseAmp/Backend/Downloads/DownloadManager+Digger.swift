//
//  DownloadManager+Digger.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Digger
import Foundation
import MuseAmpDatabaseKit

// MARK: - Digger Integration

extension DownloadManager {
    /// The album artist the server reports for the album (the Subsonic album
    /// `artist`) and the track and disc numbers it reports for the track, so
    /// the downloaded file and the library agree with the server. Values the
    /// server does not provide stay nil; ingest then keeps the file's own tags.
    nonisolated static func serverTrackTags(albumID: String, trackID: String, apiClient: APIClient) async -> TrackTags {
        do {
            guard let album = try await apiClient.album(id: albumID) else {
                return TrackTags()
            }
            let song = album.relationships?.tracks?.data.first { $0.id == trackID }
            return TrackTags(
                albumArtistName: album.attributes.artistName,
                trackNumber: song?.attributes.trackNumber,
                discNumber: song?.attributes.discNumber,
            )
        } catch {
            AppLog.warning("DownloadManager", "album tag lookup failed albumID=\(albumID): \(error.localizedDescription)")
            return TrackTags()
        }
    }

    /// Assigning the limit makes Digger invalidate its session, so only call
    /// this while no download is in flight.
    func syncDiggerConcurrencyIfNeeded() {
        guard activeCount == 0 else { return }
        let limit = maxConcurrent
        guard DiggerManager.shared.maxConcurrentTasksCount != limit else { return }
        DiggerManager.shared.maxConcurrentTasksCount = limit
    }

    func startDiggerDownload(for task: ActiveDownloadTask) {
        guard let url = task.url else {
            AppLog.error(self, "startDiggerDownload missing URL for trackID=\(task.trackID)")
            return
        }
        let trackID = task.trackID
        diggerStartedURLs.insert(url)
        DiggerManager.shared.download(with: url)
            .progress { [weak self] progress in
                DispatchQueue.main.async { self?.handleProgress(trackID: trackID, progress: progress) }
            }
            .speed { [weak self] speed in
                DispatchQueue.main.async { self?.handleSpeed(trackID: trackID, speed: speed) }
            }
            .completion { [weak self] result in
                DispatchQueue.main.async { self?.handleCompletion(trackID: trackID, result: result) }
            }
    }

    func handleProgress(trackID: String, progress: Progress) {
        guard tasks[trackID] != nil else {
            return
        }

        let fraction: Double =
            if progress.totalUnitCount > 0 {
                Double(progress.completedUnitCount) / Double(progress.totalUnitCount)
            } else {
                -1
            }

        tasks[trackID]?.progress = fraction

        if let url = tasks[trackID]?.url, !hasMarkedDownloading.contains(url) {
            hasMarkedDownloading.insert(url)
            let persistedProgress = max(fraction, 0)
            persistRecord(trackID: trackID, state: .downloading, progress: persistedProgress)
        }

        scheduleProgressPublish()
    }

    func handleSpeed(trackID: String, speed: Int64) {
        guard tasks[trackID] != nil else {
            return
        }
        tasks[trackID]?.speed = speed
        scheduleProgressPublish()
    }

    func scheduleProgressPublish() {
        guard pendingProgressPublish == nil else { return }
        let now = Date()
        let elapsed = now.timeIntervalSince(lastProgressPublishDate)
        if elapsed >= 0.2 {
            lastProgressPublishDate = now
            publishSnapshot()
        } else {
            let delay = 0.2 - elapsed
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                pendingProgressPublish = nil
                lastProgressPublishDate = Date()
                publishSnapshot()
            }
            pendingProgressPublish = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func handleCompletion(trackID: String, result: DiggerResult) {
        guard let task = tasks[trackID] else {
            AppLog.warning(self, "handleCompletion ignored: task not found for trackID=\(trackID)")
            return
        }

        switch result {
        case let .success(cachedFileURL):
            let finalURL = paths.absoluteAudioURL(for: task.destinationRelativePath)
            let tmpURL = Self.finalizingURL(for: finalURL)

            do {
                let destDir = tmpURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(
                    at: destDir,
                    withIntermediateDirectories: true,
                )
                if FileManager.default.fileExists(atPath: tmpURL.path) {
                    try FileManager.default.removeItem(at: tmpURL)
                }
                try FileManager.default.moveItem(at: cachedFileURL, to: tmpURL)

                startFinalizing(trackID: trackID, fileURL: tmpURL)
            } catch {
                AppLog.error(self, "File move failed for trackID=\(trackID): \(error.localizedDescription)")
                tasks[trackID]?.markFailed(error: error.localizedDescription)
                persistRecord(trackID: trackID, state: .failed, lastError: error.localizedDescription)
            }

            clearDiggerTracking(for: task.url)

        case let .failure(error):
            let nsError = error as NSError
            if nsError.code == NSURLErrorCancelled,
               task.state == .paused || task.state == .waitingForNetwork
            {
                clearDiggerTracking(for: task.url)
                tasks[trackID]?.url = nil
                return
            }
            if nsError.code == NSURLErrorCancelled {
                let currentRetry = tasks[trackID]?.retryCount ?? 0
                if currentRetry < 3 {
                    AppLog.warning(
                        self,
                        "Download cancelled unexpectedly for trackID=\(trackID), requeuing (retry \(currentRetry + 1)/3)",
                    )
                    tasks[trackID]?.retryCount = currentRetry + 1
                    tasks[trackID]?.state = .waiting
                    tasks[trackID]?.url = nil
                    persistRecord(trackID: trackID, state: .queued)
                    clearDiggerTracking(for: task.url)
                    publishSnapshot()
                    processNextIfNeeded()
                    return
                }
                AppLog.error(
                    self,
                    "Download cancelled repeatedly for trackID=\(trackID), marking failed after \(currentRetry) retries",
                )
            }
            AppLog.error(self, "Download failed trackID=\(trackID): \(error.localizedDescription)")
            tasks[trackID]?.markFailed(error: error.localizedDescription)
            persistRecord(trackID: trackID, state: .failed, lastError: error.localizedDescription)
            clearDiggerTracking(for: task.url)
            cleanupLocalAudioArtifacts(for: task)
        }

        publishSnapshot()
        processNextIfNeeded()
    }

    func startFinalizing(trackID: String, fileURL: URL) {
        guard let task = tasks[trackID] else {
            AppLog.warning(self, "startFinalizing missing task for trackID=\(trackID)")
            return
        }

        let finalURL = paths.absoluteAudioURL(for: task.destinationRelativePath)
        let tmpURL = Self.finalizingURL(for: finalURL)
        let ingestURL: URL
        if fileURL == finalURL {
            do {
                if FileManager.default.fileExists(atPath: tmpURL.path) {
                    try FileManager.default.removeItem(at: tmpURL)
                }
                try FileManager.default.moveItem(at: finalURL, to: tmpURL)
                ingestURL = tmpURL
            } catch {
                AppLog.error(
                    self,
                    "startFinalizing staging move failed trackID=\(trackID) error=\(error.localizedDescription)",
                )
                failTask(trackID: trackID, error: error.localizedDescription)
                return
            }
        } else {
            ingestURL = fileURL
        }

        tasks[trackID]?.state = .finalizing
        tasks[trackID]?.progress = 1
        tasks[trackID]?.speed = 0
        persistRecord(
            trackID: trackID,
            state: .finalizing,
            progress: 1,
            localRelativePath: task.destinationRelativePath,
        )
        AppLog.info(
            self, "Download finalizing trackID=\(trackID) relativePath=\(task.destinationRelativePath)",
        )
        publishSnapshot()

        let artworkURL = task.artworkURL
        let albumID = task.albumID
        let title = task.title
        let artistName = task.artistName
        let albumName = task.albumName
        let databaseManager = databaseManager
        let apiClient = apiClient
        let paths = paths
        let lyricsCacheStore = lyricsCacheStore
        Task(priority: .utility) { [weak self] in
            async let artworkData = Self.fetchArtworkData(trackID: trackID, artworkURL: artworkURL, locations: paths)
            async let lyricsDone: Void = Self.cacheLyrics(
                trackID: trackID,
                apiClient: apiClient,
                lyricsStore: lyricsCacheStore,
            )
            async let serverTags = Self.serverTrackTags(albumID: albumID, trackID: trackID, apiClient: apiClient)
            let fetchedArtworkData = await artworkData
            await lyricsDone
            let tags = await serverTags

            let lyrics = lyricsCacheStore.lyrics(for: trackID)
            let exportInfo = ExportMetadataProcessor.ExportInfo(
                trackID: trackID,
                albumID: albumID,
                artworkURL: artworkURL,
                artworkData: fetchedArtworkData,
                lyrics: lyrics,
                title: title,
                artistName: artistName,
                albumName: albumName,
                albumArtistName: tags.albumArtistName,
                trackNumber: tags.trackNumber,
                discNumber: tags.discNumber,
            )
            do {
                try await ExportMetadataProcessor.embedExportMetadata(exportInfo, into: ingestURL)
                AppLog.info("DownloadManager", "Metadata embedded trackID=\(trackID)")
            } catch {
                AppLog.warning(
                    "DownloadManager",
                    "Metadata embed failed trackID=\(trackID): \(error.localizedDescription)",
                )
            }

            let metadata = ImportedTrackMetadata(
                trackID: trackID,
                albumID: albumID,
                title: title,
                artistName: artistName,
                albumTitle: albumName ?? String(localized: "Unknown Album"),
                albumArtistName: tags.albumArtistName,
                durationSeconds: nil,
                trackNumber: tags.trackNumber,
                discNumber: tags.discNumber,
                genreName: nil,
                composerName: nil,
                releaseDate: nil,
                lyrics: lyrics,
                sourceKind: .downloaded,
            )

            do {
                _ = try await databaseManager.send(.ingestAudioFile(url: ingestURL, metadata: metadata))
                await self?.completeFinalization(trackID: trackID, ingestionError: nil)
            } catch {
                await self?.completeFinalization(trackID: trackID, ingestionError: error)
            }
        }
    }

    private nonisolated static func fetchArtworkData(
        trackID: String,
        artworkURL: URL?,
        locations: LibraryPaths,
    ) async -> Data? {
        guard let artworkURL else {
            return nil
        }
        do {
            return try await DownloadArtworkProcessor.cachedArtworkData(
                trackID: trackID,
                artworkURL: artworkURL,
                locations: locations,
                session: .shared,
            )
        } catch {
            AppLog.warning("DownloadManager", "cachedArtworkData failed trackID=\(trackID) error=\(error.localizedDescription)")
            return nil
        }
    }

    private nonisolated static func cacheLyrics(
        trackID: String,
        apiClient: APIClient,
        lyricsStore: LyricsCacheStore,
    ) async {
        do {
            let lyrics = try await apiClient.lyrics(id: trackID)
            try lyricsStore.saveLyrics(lyrics.trimmingCharacters(in: .whitespacesAndNewlines), for: trackID)
        } catch {
            AppLog.warning("DownloadManager", "cacheLyrics failed trackID=\(trackID) error=\(error.localizedDescription)")
        }
    }
}
