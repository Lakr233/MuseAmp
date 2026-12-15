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
            try database.databaseManager.allDownloads().first(where: { $0.trackID == trackID })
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

    func storageSize(forTrackIDs trackIDs: Set<String>) -> Int64 {
        storageSize("storageSize failed") { trackIDs.contains($0.trackID) }
    }

    func localLibraryStorageSize() -> Int64 {
        storageSize("localLibraryStorageSize failed") { _ in true }
    }

    private func storageSize(_ label: String, matching predicate: (AudioTrackRecord) -> Bool) -> Int64 {
        query(label, fallback: 0) {
            try database.allTracks().reduce(into: Int64.zero) { total, track in
                guard predicate(track) else {
                    return
                }
                let fileURL = paths.absoluteAudioURL(for: track.relativePath)
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    total += track.fileSizeBytes
                }
            }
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
