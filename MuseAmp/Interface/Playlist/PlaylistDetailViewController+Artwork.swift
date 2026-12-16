//
//  PlaylistDetailViewController+Artwork.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpDatabaseKit

private nonisolated struct PlaylistLocalArtworkPrefetchJob: Sendable {
    let trackID: String
    let localFileURL: URL
    let remoteURL: URL?
}

extension PlaylistDetailViewController {
    func playbackTrack(for entry: PlaylistEntry) -> PlaybackTrack {
        if let localTrack = environment.libraryDatabase.trackOrNil(byID: entry.trackID) {
            return localTrack.playbackTrack(paths: environment.paths)
        }
        return entry.playbackTrack(apiClient: environment.apiClient)
    }

    func artworkURL(for entry: PlaylistEntry) -> URL? {
        if let localTrack = environment.libraryDatabase.trackOrNil(byID: entry.trackID) {
            return environment.paths.cachedArtworkURL(for: localTrack.trackID)
        }
        return environment.apiClient.mediaURL(from: entry.artworkURL, width: 88, height: 88)
    }

    func prefetchLocalArtworkIfNeeded() {
        localArtworkPrefetchTask?.cancel()
        localArtworkPrefetchTask = nil

        guard let playlist else { return }

        let paths = environment.paths
        let jobs = playlist.songs.compactMap { entry -> PlaylistLocalArtworkPrefetchJob? in
            guard let localTrack = environment.libraryDatabase.trackOrNil(byID: entry.trackID),
                  paths.cachedArtworkURL(for: localTrack.trackID) == nil
            else { return nil }

            return PlaylistLocalArtworkPrefetchJob(
                trackID: localTrack.trackID,
                localFileURL: paths.absoluteAudioURL(for: localTrack.relativePath),
                remoteURL: environment.apiClient.mediaURL(from: entry.artworkURL, width: 600, height: 600),
            )
        }
        guard !jobs.isEmpty else { return }

        let metadataReader = environment.metadataReader
        localArtworkPrefetchTask = Task.detached(priority: .utility) { [weak self] in
            var updatedTrackIDs = Set<String>()
            for job in jobs where !Task.isCancelled {
                if await Self.cacheArtworkIfMissing(for: job, paths: paths, metadataReader: metadataReader) {
                    updatedTrackIDs.insert(job.trackID)
                }
            }

            let writtenTrackIDs = updatedTrackIDs
            await MainActor.run { [weak self] in
                guard let self else { return }
                localArtworkPrefetchTask = nil
                guard !writtenTrackIDs.isEmpty else { return }
                NotificationCenter.default.post(
                    name: .artworkDidUpdate,
                    object: nil,
                    userInfo: [AppNotificationUserInfoKey.trackIDs: Array(writtenTrackIDs)],
                )
            }
        }
    }

    private nonisolated static func cacheArtworkIfMissing(
        for job: PlaylistLocalArtworkPrefetchJob,
        paths: LibraryPaths,
        metadataReader: EmbeddedMetadataReader,
    ) async -> Bool {
        guard paths.cachedArtworkURL(for: job.trackID) == nil else { return false }
        let destinationURL = paths.artworkCacheURL(for: job.trackID)

        if let artworkData = await metadataReader.extractArtwork(from: job.localFileURL) {
            do {
                try FileManager.default.createDirectory(at: paths.artworkCacheDirectory, withIntermediateDirectories: true)
                try artworkData.write(to: destinationURL, options: .atomic)
                AppLog.info("PlaylistDetailViewController", "stored embedded artwork trackID=\(job.trackID)")
                return true
            } catch {
                AppLog.error(
                    "PlaylistDetailViewController",
                    "store embedded artwork failed trackID=\(job.trackID) error=\(error.localizedDescription)",
                )
            }
        }

        guard let remoteURL = job.remoteURL else { return false }
        do {
            try FileManager.default.createDirectory(at: paths.artworkCacheDirectory, withIntermediateDirectories: true)
            _ = try await DownloadArtworkProcessor.cachedArtworkData(
                trackID: job.trackID,
                artworkURL: remoteURL,
                locations: paths,
                session: .shared,
            )
            AppLog.info("PlaylistDetailViewController", "stored remote artwork trackID=\(job.trackID)")
            return true
        } catch {
            AppLog.error(
                "PlaylistDetailViewController",
                "store remote artwork failed trackID=\(job.trackID) error=\(error.localizedDescription)",
            )
            return false
        }
    }
}
