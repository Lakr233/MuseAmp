//
//  DatabaseManager+Queries.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

/// Every read throws on failure and never returns an empty result in place of
/// an error, so a caller can keep what it already shows.
public extension DatabaseManager {
    func allTracks() throws -> [AudioTrackRecord] {
        try requireIndexStore().allTracks()
    }

    func track(trackID: String) throws -> AudioTrackRecord? {
        try requireIndexStore().track(byID: trackID)
    }

    func allTrackRelativePaths() throws -> [String: String] {
        try requireIndexStore().allTrackRelativePaths()
    }

    func listAlbums() throws -> [AlbumGroup] {
        try requireIndexStore().listAlbums(artworkFileExists: cacheCoordinator.hasArtwork)
    }

    /// One local album, built with the same rules as `listAlbums()` (title,
    /// album artist, cover from a track whose artwork cache exists), or nil
    /// when no track of it is in the library.
    func album(albumID: String) throws -> AlbumGroup? {
        try requireIndexStore().album(albumID: albumID, artworkFileExists: cacheCoordinator.hasArtwork)
    }

    func tracks(inAlbumID albumID: String) throws -> [AudioTrackRecord] {
        try requireIndexStore().tracks(inAlbumID: albumID)
    }

    // MARK: - Batch and narrow reads

    /// The rows for these track IDs, keyed by ID; IDs without a row are
    /// absent. Any number of IDs.
    func tracks(byIDs trackIDs: some Collection<String>) throws -> [String: AudioTrackRecord] {
        try requireIndexStore().tracks(byIDs: trackIDs)
    }

    /// Library-relative file paths for these track IDs; IDs without a row
    /// are absent.
    func relativePaths(forTrackIDs trackIDs: some Collection<String>) throws -> [String: String] {
        try requireIndexStore().relativePaths(forTrackIDs: trackIDs)
    }

    /// The IDs among `trackIDs` that have a row and whose file exists.
    func downloadedTrackIDs(among trackIDs: some Collection<String>) throws -> Set<String> {
        let rows = try requireIndexStore().fileRows(forTrackIDs: Array(trackIDs))
        return Set(rows.lazy.filter { self.fileExists(relativePath: $0.relativePath) }.map(\.trackID))
    }

    func trackCount() throws -> Int {
        try requireIndexStore().trackCount()
    }

    func allTrackTitles() throws -> [String] {
        try requireIndexStore().allTrackTitles()
    }

    /// Bytes on disk of these tracks, counting only rows whose file exists.
    func storageSize(forTrackIDs trackIDs: some Collection<String>) throws -> Int64 {
        try storageSize(of: requireIndexStore().fileRows(forTrackIDs: Array(trackIDs)))
    }

    /// Bytes on disk of every track, counting only rows whose file exists.
    func totalStorageSize() throws -> Int64 {
        try storageSize(of: requireIndexStore().fileRows(forTrackIDs: nil))
    }

    func activeDownloads() throws -> [DownloadJob] {
        try requireStateStore().activeDownloads()
    }

    func allDownloads() throws -> [DownloadJob] {
        try requireStateStore().allDownloads()
    }

    func failedDownloads() throws -> [DownloadJob] {
        try requireStateStore().failedDownloads()
    }

    /// The most recently updated download job of this track (indexed).
    func downloadJob(trackID: String) throws -> DownloadJob? {
        try requireStateStore().downloadJob(trackID: trackID)
    }

    /// Every playlist with its entries, most recently updated first. Entry
    /// `lyrics` is always nil: the text lives in `LyricsCacheStore`.
    func fetchPlaylists() throws -> [Playlist] {
        try requireStateStore().fetchPlaylists()
    }

    /// One playlist with its entries; entry `lyrics` is always nil.
    func fetchPlaylist(id: UUID) throws -> Playlist? {
        try requireStateStore().fetchPlaylist(id: id)
    }
}

extension DatabaseManager {
    func fileExists(relativePath: String) -> Bool {
        FileManager.default.fileExists(atPath: paths.absoluteAudioURL(for: relativePath).path)
    }

    private func storageSize(of rows: [TrackFileRow]) -> Int64 {
        rows.reduce(into: Int64.zero) { total, row in
            if fileExists(relativePath: row.relativePath) {
                total += row.sizeBytes
            }
        }
    }
}
