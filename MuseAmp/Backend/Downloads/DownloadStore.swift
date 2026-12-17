//
//  DownloadStore.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpDatabaseKit

final nonisolated class DownloadStore {
    private let database: MusicLibraryDatabase
    private let paths: LibraryPaths

    init(database: MusicLibraryDatabase, paths: LibraryPaths) {
        self.database = database
        self.paths = paths
    }

    // MARK: - Download Jobs (active/in-progress only)

    func activeRecords() -> [DownloadJob] {
        query("activeRecords failed", fallback: []) {
            try database.databaseManager.activeDownloads()
        }
    }

    func failedRecords() -> [DownloadJob] {
        query("failedRecords failed", fallback: []) {
            try database.databaseManager.failedDownloads()
        }
    }

    func record(trackID: String) -> DownloadJob? {
        query("record(trackID:) failed trackID=\(trackID)", fallback: nil) {
            try database.databaseManager.downloadJob(trackID: trackID)
        }
    }

    func upsert(_ job: DownloadJob) {
        query("upsert failed id=\(job.jobID)", fallback: ()) {
            _ = try database.databaseManager.sendSynchronously(.upsertDownloadJob(job))
        }
    }

    func deleteRecords(trackIDs: [String]) {
        guard !trackIDs.isEmpty else {
            return
        }
        query("deleteRecords failed count=\(trackIDs.count)", fallback: ()) {
            _ = try database.databaseManager.sendSynchronously(.deleteDownloadJobs(trackIDs: trackIDs))
        }
    }

    // MARK: - Downloaded Status (from tracks table)

    func isDownloaded(trackID: String) -> Bool {
        guard let track = database.trackOrNil(byID: trackID) else {
            return false
        }
        let fileURL = paths.absoluteAudioURL(for: track.relativePath)
        let exists = FileManager.default.fileExists(atPath: fileURL.path)
        AppLog.verbose(
            self,
            "isDownloaded trackID=\(trackID) trackExists=true fileExists=\(exists) relativePath='\(track.relativePath)'",
        )
        return exists
    }

    /// The listed tracks that have a row and a file on disk, in one query.
    func downloadedTrackIDs(among trackIDs: [String]) -> Set<String> {
        query("downloadedTrackIDs failed count=\(trackIDs.count)", fallback: []) {
            try database.databaseManager.downloadedTrackIDs(among: trackIDs)
        }
    }

    /// Stored size of these tracks, counting only files that exist. Reads
    /// three columns of the listed rows, not the whole table.
    func storageSize(forTrackIDs trackIDs: Set<String>) -> Int64 {
        query("storageSize failed", fallback: 0) {
            try database.databaseManager.storageSize(forTrackIDs: trackIDs)
        }
    }

    func localLibraryStorageSize() -> Int64 {
        query("localLibraryStorageSize failed", fallback: 0) {
            try database.databaseManager.totalStorageSize()
        }
    }

    private func query<T>(_ label: String, fallback: T, _ body: () throws -> T) -> T {
        do {
            return try body()
        } catch {
            AppLog.error(self, "\(label): \(error)")
            return fallback
        }
    }
}
