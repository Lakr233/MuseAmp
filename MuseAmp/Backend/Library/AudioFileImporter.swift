//
//  AudioFileImporter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

@preconcurrency import AVFoundation
import Foundation
import MuseAmpDatabaseKit
import UniformTypeIdentifiers

nonisolated struct AudioImportResult {
    let succeeded: Int
    let duplicates: Int
    let noMetadata: Int
    let errors: Int
    /// The songs the files are in the library now, in file order: each
    /// imported file's, and a duplicate's copy already there. A drop on a
    /// playlist adds these.
    var trackIDs: [String] = []
}

final class AudioFileImporter: @unchecked Sendable {
    nonisolated static let importableAudioExtensions: Set<String> = [
        "mp3", "m4a", "flac", "wav", "aac", "aiff", "alac", "ogg", "wma", "opus",
    ]

    private let paths: LibraryPaths
    private let database: MusicLibraryDatabase
    private let metadataReader: EmbeddedMetadataReader

    init(
        paths: LibraryPaths,
        database: MusicLibraryDatabase,
        metadataReader: EmbeddedMetadataReader,
    ) {
        self.paths = paths
        self.database = database
        self.metadataReader = metadataReader
    }

    func importFiles(
        urls: [URL],
        allowsBackgroundArtworkFetch: Bool = true,
        progressCallback: (@MainActor (_ current: Int, _ total: Int) -> Void)? = nil,
    ) async -> AudioImportResult {
        // Hold security-scoped access on the original picker URLs for the
        // entire import. Folder picks grant access to descendants through the
        // parent scope, so we must keep it alive until all reads/copies finish.
        let scopedURLs = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scopedURLs.forEach { $0.stopAccessingSecurityScopedResource() } }

        let audioFiles = discoverAudioFiles(from: urls)
        let missingURLs = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }
        AppLog.info(
            self, "importFiles starting with \(audioFiles.count) audio file(s) from \(urls.count) URL(s) missing=\(missingURLs.count)",
        )
        for url in missingURLs {
            AppLog.warning(self, "importFiles source missing file='\(url.lastPathComponent)'")
        }

        var succeeded = 0
        var duplicates = 0
        var noMetadata = 0
        var errors = missingURLs.count
        var importedTracks: [ImportedTrack] = []
        var trackIDs: [String] = []

        var existingTracks: [AudioTrackRecord]
        do {
            existingTracks = try database.allTracks()
        } catch {
            AppLog.error(self, "importFiles failed to load existing tracks: \(error)")
            return AudioImportResult(succeeded: 0, duplicates: 0, noMetadata: 0, errors: audioFiles.count + missingURLs.count)
        }

        let totalFiles = audioFiles.count
        // One library change for the whole import (at most one every 2 s),
        // not one per file.
        await database.databaseManager.withChangeBatch {
            for (index, fileURL) in audioFiles.enumerated() {
                progressCallback?(index + 1, totalFiles)
                do {
                    let result = try await importSingleFile(
                        fileURL: fileURL,
                        existingTracks: &existingTracks,
                    )
                    switch result {
                    case let .success(importedTrack):
                        succeeded += 1
                        importedTracks.append(importedTrack)
                        trackIDs.append(importedTrack.trackID)
                    case let .duplicate(existingTrackID):
                        duplicates += 1
                        if let existingTrackID {
                            trackIDs.append(existingTrackID)
                        }
                    case .noMetadata:
                        noMetadata += 1
                    }
                } catch {
                    AppLog.error(self, "importFiles failed for '\(fileURL.lastPathComponent)': \(error)")
                    errors += 1
                }
            }
        }

        if succeeded > 0, allowsBackgroundArtworkFetch {
            enqueueBackgroundArtworkFetchesIfNeeded(for: importedTracks)
        }

        let result = AudioImportResult(
            succeeded: succeeded, duplicates: duplicates, noMetadata: noMetadata, errors: errors, trackIDs: trackIDs,
        )
        AppLog.info(
            self,
            "importFiles finished succeeded=\(succeeded) duplicates=\(duplicates) noMetadata=\(noMetadata) errors=\(errors)",
        )
        return result
    }
}

private extension AudioFileImporter {
    enum SingleImportResult {
        case success(ImportedTrack)
        /// The song is in the library already, under this ID when known.
        case duplicate(trackID: String?)
        case noMetadata
    }

    struct ImportedTrack {
        let trackID: String
        let artworkURL: URL?
        let hasEmbeddedArtwork: Bool
    }

    struct EmbeddedCatalogIDs {
        let trackID: String
        let albumID: String
        let artworkURL: URL?
    }

    func importSingleFile(
        fileURL: URL,
        existingTracks: inout [AudioTrackRecord],
    ) async throws -> SingleImportResult {
        let ext = fileURL.pathExtension.lowercased()
        let resolvedExtension = ext.isEmpty ? "m4a" : ext
        let fileName = fileURL.deletingPathExtension().lastPathComponent

        let asset = AVURLAsset(url: fileURL)
        let duration = try await asset.load(.duration)
        let durationSeconds = max(CMTimeGetSeconds(duration), 0)
        let metadataItems = try await AVMetadataHelper.collectMetadataItems(from: asset)
        let initialAttributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSizeForLog = (initialAttributes?[.size] as? NSNumber)?.int64Value ?? -1
        AppLog.info(
            self,
            "importSingleFile inspecting file='\(fileName)' ext=\(ext) durationSeconds=\(String(format: "%.2f", durationSeconds)) metadataItems=\(metadataItems.count) fileSize=\(fileSizeForLog)",
        )

        guard let catalogIDs = await extractCatalogIDs(from: metadataItems) else {
            AppLog.warning(
                self,
                "importSingleFile noCatalogMetadata file='\(fileName)' metadataItems=\(metadataItems.count) (sender likely did not embed catalog comment JSON)",
            )
            return .noMetadata
        }

        let trackID = catalogIDs.trackID
        let albumID = catalogIDs.albumID
        AppLog.info(
            self,
            "importSingleFile extracted catalog metadata file='\(fileName)' trackID=\(trackID) albumID=\(albumID) hasArtworkURL=\(catalogIDs.artworkURL != nil)",
        )

        let title = await AVMetadataHelper.firstString(in: metadataItems, matching: ["title", "songName"])
        let artist = await AVMetadataHelper.firstString(in: metadataItems, matching: ["artist"])
        let album = await AVMetadataHelper.firstString(in: metadataItems, matching: ["albumName", "album"])

        guard let title, !title.isEmpty, let artist, !artist.isEmpty else {
            AppLog.warning(
                self,
                "importSingleFile noMetadata file='\(fileName)' trackID=\(trackID) hasTitle=\(title?.isEmpty == false) hasArtist=\(artist?.isEmpty == false) hasAlbum=\(album?.isEmpty == false) (catalog IDs present but display strings missing)",
            )
            return .noMetadata
        }

        let albumName = album ?? String(localized: "Unknown Album")
        if let existing = duplicate(
            title: title, artist: artist, album: albumName, duration: durationSeconds, in: existingTracks,
        ) {
            AppLog.verbose(self, "importSingleFile duplicate title='\(title)' artist='\(artist)'")
            return .duplicate(trackID: existing.trackID)
        }

        let destinationRelativePath =
            "\(sanitizePathComponent(albumID))/\(sanitizePathComponent(trackID)).\(resolvedExtension)"
        let destURL = paths.absoluteAudioURL(for: destinationRelativePath)
        if FileManager.default.fileExists(atPath: destURL.path) {
            AppLog.verbose(
                self, "importSingleFile file already exists trackID=\(trackID) albumID=\(albumID)",
            )
            return .duplicate(trackID: trackID)
        }

        let sourceAttributes = try initialAttributes ?? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (sourceAttributes[.size] as? NSNumber)?.int64Value ?? 0
        let modifiedAt = sourceAttributes[.modificationDate] as? Date ?? .init()
        let inspectedRecord = try await metadataReader.makeTrackRecord(
            fileURL: fileURL,
            relativePath: destinationRelativePath,
            trackID: trackID,
            albumID: albumID,
            fileSize: fileSize,
            modifiedAt: modifiedAt,
            asset: asset,
            metadataItems: metadataItems,
        )

        let stagingURL = paths.incomingDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: false)
            .appendingPathExtension(resolvedExtension)
        try FileManager.default.createDirectory(
            at: paths.incomingDirectory,
            withIntermediateDirectories: true,
        )
        try FileManager.default.copyItem(at: fileURL, to: stagingURL)

        let embeddedLyrics = await metadataReader.extractLyrics(from: metadataItems)

        let metadata = ImportedTrackMetadata(
            trackID: trackID,
            albumID: albumID,
            title: inspectedRecord.title,
            artistName: inspectedRecord.artistName,
            albumTitle: inspectedRecord.albumTitle,
            albumArtistName: inspectedRecord.albumArtistName,
            durationSeconds: inspectedRecord.durationSeconds,
            trackNumber: inspectedRecord.trackNumber,
            discNumber: inspectedRecord.discNumber,
            genreName: inspectedRecord.genreName,
            composerName: inspectedRecord.composerName,
            releaseDate: inspectedRecord.releaseDate,
            lyrics: embeddedLyrics,
            sourceKind: .imported,
        )

        let ingestedRecord: AudioTrackRecord
        do {
            ingestedRecord = try await database.ingestAudioFile(url: stagingURL, metadata: metadata)
        } catch {
            if FileManager.default.fileExists(atPath: stagingURL.path) {
                try? FileManager.default.removeItem(at: stagingURL)
            }
            throw error
        }

        existingTracks.append(ingestedRecord)
        return .success(
            ImportedTrack(
                trackID: trackID,
                artworkURL: catalogIDs.artworkURL,
                hasEmbeddedArtwork: ingestedRecord.hasEmbeddedArtwork,
            ),
        )
    }

    func extractCatalogIDs(from items: [AVMetadataItem]) async -> EmbeddedCatalogIDs? {
        guard let comment = await AVMetadataHelper.catalogComment(in: items, matching: {
            $0.trackID?.isCatalogID == true && $0.albumID?.isCatalogID == true
        }),
            let trackID = comment.trackID,
            let albumID = comment.albumID
        else {
            return nil
        }
        let artworkURL = comment.trimmedArtworkURLString.flatMap { raw -> URL? in
            if let url = URL(string: raw) {
                return url
            }
            AppLog.warning(self, "extractCatalogIDs invalid artworkURL='\(raw)' trackID=\(trackID)")
            return nil
        }
        return EmbeddedCatalogIDs(trackID: trackID, albumID: albumID, artworkURL: artworkURL)
    }

    /// The library's copy of the song, matched by title, artist, album and
    /// length.
    func duplicate(
        title: String, artist: String, album: String, duration: Double, in tracks: [AudioTrackRecord],
    ) -> AudioTrackRecord? {
        tracks.first { track in
            track.title.caseInsensitiveCompare(title) == .orderedSame
                && track.artistName.caseInsensitiveCompare(artist) == .orderedSame
                && track.albumTitle.caseInsensitiveCompare(album) == .orderedSame
                && abs(track.durationSeconds - duration) < 2.0
        }
    }

    func discoverAudioFiles(from urls: [URL]) -> [URL] {
        var files: [URL] = []
        let fm = FileManager.default

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }

            if isDir.boolValue {
                guard
                    let enumerator = fm.enumerator(
                        at: url,
                        includingPropertiesForKeys: [.isRegularFileKey, .contentTypeKey],
                        options: [.skipsHiddenFiles],
                    )
                else { continue }

                for case let fileURL as URL in enumerator {
                    if isAudioFile(fileURL) {
                        files.append(fileURL)
                    }
                }
            } else if isAudioFile(url) {
                files.append(url)
            }
        }
        return files
    }

    func isAudioFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey]),
              values.isRegularFile == true
        else { return false }

        if let contentType = values.contentType, contentType.conforms(to: .audio) {
            return true
        }

        return Self.importableAudioExtensions.contains(url.pathExtension.lowercased())
    }

    func enqueueBackgroundArtworkFetchesIfNeeded(for importedTracks: [ImportedTrack]) {
        let candidates = importedTracks.compactMap { track -> (trackID: String, artworkURL: URL)? in
            guard !track.hasEmbeddedArtwork, let artworkURL = track.artworkURL else {
                return nil
            }
            return (track.trackID, artworkURL)
        }
        guard !candidates.isEmpty else {
            return
        }

        AppLog.info(self, "importFiles enqueued background artwork fetches count=\(candidates.count)")
        let paths = paths
        Task.detached(priority: .utility) {
            for candidate in candidates {
                do {
                    let artworkData = try await DownloadArtworkProcessor.cachedArtworkData(
                        trackID: candidate.trackID,
                        artworkURL: candidate.artworkURL,
                        locations: paths,
                        session: .shared,
                    )
                    guard !artworkData.isEmpty else {
                        AppLog.warning(
                            "AudioFileImporter",
                            "background artwork fetch returned empty data trackID=\(candidate.trackID)",
                        )
                        continue
                    }

                    AppLog.info(
                        "AudioFileImporter", "background artwork fetch succeeded trackID=\(candidate.trackID)",
                    )
                    await MainActor.run {
                        NotificationCenter.default.post(
                            name: .artworkDidUpdate,
                            object: nil,
                            userInfo: [AppNotificationUserInfoKey.trackIDs: [candidate.trackID]],
                        )
                    }
                } catch {
                    AppLog.warning(
                        "AudioFileImporter",
                        "background artwork fetch failed trackID=\(candidate.trackID) error=\(error.localizedDescription)",
                    )
                }
            }
        }
    }
}
