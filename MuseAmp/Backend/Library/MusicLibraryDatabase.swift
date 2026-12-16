//
//  MusicLibraryDatabase.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpDatabaseKit

final nonisolated class MusicLibraryDatabase: @unchecked Sendable {
    struct SyncResult: Sendable {
        let filesScanned: Int
        let upserts: Int
        let deletions: Int
        let removedInvalidFiles: [RemovedInvalidFile]
    }

    let paths: LibraryPaths
    let databaseManager: DatabaseManager

    init(databaseManager: DatabaseManager, paths: LibraryPaths) {
        self.databaseManager = databaseManager
        self.paths = paths
    }

    func ingestAudioFile(url: URL, metadata: ImportedTrackMetadata) async throws -> AudioTrackRecord {
        let result = try await databaseManager.send(.ingestAudioFile(url: url, metadata: metadata))
        guard case let .ingestedTrack(record) = result else {
            throw NSError(domain: "MusicLibraryDatabase", code: 3)
        }
        return record
    }

    func allTracks() throws -> [AudioTrackRecord] {
        try databaseManager.allTracks()
    }

    func track(byID trackID: String) throws -> AudioTrackRecord? {
        try databaseManager.track(trackID: trackID)
    }

    func trackOrNil(byID trackID: String) -> AudioTrackRecord? {
        do {
            return try track(byID: trackID)
        } catch {
            AppLog.error(self, "trackOrNil failed trackID=\(trackID): \(error)")
            return nil
        }
    }

    /// `relative_path` for these track IDs; IDs without a row are absent.
    func relativePaths(forTrackIDs trackIDs: some Collection<String>) throws -> [String: String] {
        try databaseManager.relativePaths(forTrackIDs: trackIDs)
    }

    func searchTracks(query: String) throws -> [AudioTrackRecord] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return []
        }

        let queryForms = SearchTextMatcher.normalizedQueryForms(for: trimmedQuery)
        guard !queryForms.isEmpty else {
            return []
        }

        let matches = try allTracks()
            .filter { track in
                SearchTextMatcher.matches(track.title, queryForms: queryForms)
                    || SearchTextMatcher.matches(track.artistName, queryForms: queryForms)
                    || SearchTextMatcher.matches(track.albumTitle, queryForms: queryForms)
            }
            .sorted { lhs, rhs in
                let lhsTitleMatch = SearchTextMatcher.matches(lhs.title, queryForms: queryForms)
                let rhsTitleMatch = SearchTextMatcher.matches(rhs.title, queryForms: queryForms)
                if lhsTitleMatch != rhsTitleMatch {
                    return lhsTitleMatch
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        return Array(matches.prefix(50))
    }

    func allAlbums() throws -> [AlbumGroup] {
        try databaseManager.listAlbums()
    }

    func removeTrack(trackID: String) {
        do {
            _ = try databaseManager.sendSynchronously(.removeTrack(trackID: trackID))
        } catch {
            AppLog.error(self, "removeTrack failed trackID=\(trackID) error=\(error)")
        }
    }

    func removeTracks(_ tracks: [AudioTrackRecord]) {
        removeTracks(trackIDs: tracks.map(\.trackID))
    }

    /// Removes the tracks in one command: one transaction for the rows and
    /// one library change for the whole selection.
    func removeTracks(trackIDs: [String]) {
        guard !trackIDs.isEmpty else {
            return
        }

        AppLog.info(self, "removeTracks count=\(trackIDs.count)")
        do {
            _ = try databaseManager.sendSynchronously(.removeTracks(trackIDs: trackIDs))
        } catch {
            AppLog.error(self, "removeTracks failed count=\(trackIDs.count) error=\(error)")
        }
    }

    @discardableResult
    func syncLibrary(
        forceArtwork: Bool = false,
        progressCallback: (@Sendable (Int, Int) -> Void)? = nil,
    ) async throws -> SyncResult {
        let result = try await databaseManager.send(
            .rebuildIndex(pruneInvalidFiles: true, forceArtwork: forceArtwork),
            progressCallback: progressCallback,
        )
        if case let .rebuild(scanned, upserted, deleted, removedInvalidFiles) = result {
            AppLog.info(
                self,
                "syncLibrary finished files=\(scanned) upserts=\(upserted) deletions=\(deleted) invalid=\(removedInvalidFiles.count)",
            )
            return SyncResult(
                filesScanned: scanned,
                upserts: upserted,
                deletions: deleted,
                removedInvalidFiles: removedInvalidFiles,
            )
        }

        AppLog.warning(self, "syncLibrary returned unexpected result")
        return SyncResult(filesScanned: 0, upserts: 0, deletions: 0, removedInvalidFiles: [])
    }

    func removeAllStoredSongs() async throws {
        let trackIDs = try Array(databaseManager.allTrackRelativePaths().keys)
        _ = try databaseManager.sendSynchronously(.removeTracks(trackIDs: trackIDs))
    }
}
