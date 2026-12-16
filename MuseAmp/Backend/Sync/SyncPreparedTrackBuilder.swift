//
//  SyncPreparedTrackBuilder.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

@preconcurrency import AVFoundation
import Foundation
import MuseAmpDatabaseKit

nonisolated struct PreparedTransferSkippedItem: Hashable, Sendable {
    let trackID: String
    let title: String
    let artistName: String
    let reason: String
    /// False when the file itself is fine and preparing it failed for
    /// another reason, such as a timeout. Only unreadable songs are offered
    /// for removal.
    var isSourceUnreadable = true
}

nonisolated extension [PreparedTransferSkippedItem] {
    /// True when every song was skipped because its file cannot be read.
    var areAllSourcesUnreadable: Bool {
        allSatisfy(\.isSourceUnreadable)
    }
}

nonisolated struct PreparedTransferBatch {
    let manifest: SyncManifest
    let filesByTrackID: [String: URL]
    let cleanupDirectoryURL: URL
    let skippedItems: [PreparedTransferSkippedItem]

    var preparedURLs: [URL] {
        manifest.entries.compactMap { filesByTrackID[$0.trackID] }
    }
}

final nonisolated class SyncPreparedTrackBuilder: @unchecked Sendable {
    let paths: LibraryPaths
    let lyricsCacheStore: LyricsCacheStore?
    let apiClient: APIClient?

    init(
        paths: LibraryPaths,
        lyricsCacheStore: LyricsCacheStore? = nil,
        apiClient: APIClient? = nil,
    ) {
        self.paths = paths
        self.lyricsCacheStore = lyricsCacheStore
        self.apiClient = apiClient
    }

    func prepareBatch(
        deviceName: String,
        tracks: [AudioTrackRecord],
        session: SyncPlaylistSession? = nil,
        includeLyrics: Bool = false,
        progress: (@Sendable @MainActor (_ current: Int, _ total: Int) -> Void)? = nil,
    ) async throws -> PreparedTransferBatch {
        AppLog.info(
            self,
            "prepareBatch(tracks:) entry deviceName='\(sanitizedLogText(deviceName, maxLength: 60))' tracks=\(tracks.count) hasSession=\(session != nil) includeLyrics=\(includeLyrics)",
        )
        let items = tracks.map { track in
            SongExportItem(
                sourceURL: paths.absoluteAudioURL(for: track.relativePath),
                artistName: track.artistName,
                title: track.title,
                trackID: track.trackID,
                albumID: track.albumID,
                albumName: track.albumTitle.nilIfEmpty,
            )
        }
        return try await prepareBatch(
            deviceName: deviceName,
            items: items,
            session: session,
            includeLyrics: includeLyrics,
            progress: progress,
        )
    }

    func prepareBatch(
        deviceName: String,
        items: [SongExportItem],
        session: SyncPlaylistSession? = nil,
        includeLyrics: Bool = false,
        progress: (@Sendable @MainActor (_ current: Int, _ total: Int) -> Void)? = nil,
    ) async throws -> PreparedTransferBatch {
        guard !items.isEmpty else {
            throw SyncTransferError.noPreparedSongs
        }

        // A detached task does not inherit task-local values.
        let exportTimeout = DownloadArtworkProcessor.defaultExportTimeout
        let detachedTask = Task.detached(priority: .userInitiated) { [self] () -> PreparedTransferBatch in
            assert(!Thread.isMainThread)
            let cleanupDirectoryURL = try makeCleanupDirectory()
            var entries: [SyncManifestEntry] = []
            var filesByTrackID: [String: URL] = [:]
            var skippedItems: [PreparedTransferSkippedItem] = []
            var usedFileNames = Set<String>()

            do {
                for (index, item) in items.enumerated() {
                    try Task.checkCancellation()
                    await progress?(index + 1, items.count)

                    do {
                        let prepared = try await DownloadArtworkProcessor.exportTimeoutScope.withValue(exportTimeout) {
                            try await prepareItemWithMetadata(
                                item,
                                cleanupDirectoryURL: cleanupDirectoryURL,
                                usedFileNames: &usedFileNames,
                                includeLyrics: includeLyrics,
                            )
                        }
                        entries.append(prepared.entry)
                        filesByTrackID[prepared.entry.trackID] = prepared.fileURL
                    } catch {
                        try Task.checkCancellation()
                        let isSourceUnreadable = await sourceIsUnreadable(at: item.sourceURL)
                        AppLog.warning(
                            self,
                            "prepareBatch skipped trackID=\(item.trackID) title='\(sanitizedLogText(item.title, maxLength: 80))' sourceUnreadable=\(isSourceUnreadable) error=\(error.localizedDescription)",
                        )
                        skippedItems.append(PreparedTransferSkippedItem(
                            trackID: item.trackID,
                            title: item.title,
                            artistName: item.artistName,
                            reason: error.localizedDescription,
                            isSourceUnreadable: isSourceUnreadable,
                        ))
                    }
                }
                // A cancel during the last song must not hand back a batch.
                try Task.checkCancellation()

                guard !entries.isEmpty else {
                    throw SyncTransferError.noPreparedSongs
                }
            } catch {
                AppLog.info(self, "prepareBatch abandoned prepared=\(entries.count)/\(items.count) error=\(error.localizedDescription)")
                removeSyncItemIfExists(at: cleanupDirectoryURL, owner: self, context: "cleanup")
                throw error
            }

            var effectiveSession = session
            if let session, !skippedItems.isEmpty {
                let preparedTrackIDs = Set(entries.map(\.trackID))
                effectiveSession = SyncPlaylistSession(
                    playlistName: session.playlistName,
                    sessionID: session.sessionID,
                    orderedTrackIDs: session.orderedTrackIDs.filter { preparedTrackIDs.contains($0) },
                    createdAt: session.createdAt,
                )
                AppLog.info(
                    self,
                    "prepareBatch filtered session tracks \(session.orderedTrackIDs.count) -> \(effectiveSession?.orderedTrackIDs.count ?? 0) after skips",
                )
            }
            let manifest = SyncManifest(
                deviceName: deviceName,
                session: effectiveSession,
                entries: entries,
            )
            AppLog.info(self, "prepareBatch prepared \(entries.count)/\(items.count) track(s) skipped=\(skippedItems.count)")
            return PreparedTransferBatch(
                manifest: manifest,
                filesByTrackID: filesByTrackID,
                cleanupDirectoryURL: cleanupDirectoryURL,
                skippedItems: skippedItems,
            )
        }

        return try await withTaskCancellationHandler {
            try await detachedTask.value
        } onCancel: {
            detachedTask.cancel()
        }
    }

    func cleanup(batch: PreparedTransferBatch?) {
        guard let batch else {
            return
        }
        removeSyncItemIfExists(at: batch.cleanupDirectoryURL, owner: self, context: "cleanup")
    }
}

nonisolated extension SyncPreparedTrackBuilder {
    struct PreparedTrack {
        let entry: SyncManifestEntry
        let fileURL: URL
    }

    /// File systems cap a name at 255 bytes. Leave room for a " 99" suffix
    /// and the extension so `linkItem`/`copyItem` never fail with
    /// ENAMETOOLONG on long artist and title tags.
    static let maxFileBaseNameByteCount = 200

    /// A sanitized base name for a file written from artist and title tags,
    /// short enough for the file system.
    static func fileSystemSafeBaseName(_ baseName: String, fallback: String) -> String {
        truncatedFileBaseName(
            sanitizeDisplayFileName(baseName, fallback: fallback),
            fallback: fallback,
        )
    }

    static func truncatedFileBaseName(_ baseName: String, fallback: String) -> String {
        guard baseName.utf8.count > maxFileBaseNameByteCount else {
            return baseName
        }
        return baseName.truncatedToUTF8ByteLimit(maxFileBaseNameByteCount).nilIfEmpty ?? fallback
    }

    func sourceHasCatalogComment(at fileURL: URL, expectedTrackID: String) async -> Bool {
        guard let items = await loadMetadataItems(at: fileURL, trackID: expectedTrackID) else {
            return false
        }
        return await hasCatalogComment(
            in: items,
            expectedTrackID: expectedTrackID,
            fileName: fileURL.lastPathComponent,
        )
    }

    func fetchOrCachedLyrics(for trackID: String) async -> String? {
        if let cached = lyricsCacheStore?.lyrics(for: trackID).nilIfEmpty {
            return cached
        }
        guard let apiClient else { return nil }
        do {
            guard let normalized = try await apiClient.lyrics(id: trackID).nilIfEmpty else {
                return nil
            }
            do {
                try lyricsCacheStore?.saveLyrics(normalized, for: trackID)
            } catch {
                AppLog.warning(
                    self,
                    "fetchOrCachedLyrics saveLyrics failed trackID=\(trackID) error=\(error.localizedDescription)",
                )
            }
            AppLog.verbose(self, "fetchOrCachedLyrics fetched trackID=\(trackID) length=\(normalized.count)")
            return normalized
        } catch {
            AppLog.verbose(self, "fetchOrCachedLyrics fetch failed trackID=\(trackID) error=\(error.localizedDescription)")
            return nil
        }
    }
}

private nonisolated extension SyncPreparedTrackBuilder {
    func makeCleanupDirectory() throws -> URL {
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "\(SyncTransferSession.temporaryDirectoryPrefix)\(UUID().uuidString)",
                isDirectory: true,
            )
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
        )
        return directoryURL
    }

    func prepareItemWithMetadata(
        _ item: SongExportItem,
        cleanupDirectoryURL: URL,
        usedFileNames: inout Set<String>,
        includeLyrics: Bool = false,
    ) async throws -> PreparedTrack {
        assert(!Thread.isMainThread)
        let audioFileName = uniquePreparedFileName(
            baseName: item.preferredFileBaseName,
            fileExtension: item.sourceURL.pathExtension.nilIfEmpty ?? "m4a",
            fallbackTrackID: item.trackID,
            usedFileNames: &usedFileNames,
        )
        let destinationURL = cleanupDirectoryURL.appendingPathComponent(audioFileName)

        try copyExportSource(item.sourceURL, to: destinationURL)

        if includeLyrics {
            AppLog.info(
                self,
                "prepareItemWithMetadata embedding metadata+lyrics trackID=\(item.trackID) albumID=\(item.albumID ?? "nil") hasArtworkURL=\(item.artworkURL != nil) title='\(sanitizedLogText(item.title, maxLength: 40))' artist='\(sanitizedLogText(item.artistName, maxLength: 40))'",
            )
            let lyrics = await fetchOrCachedLyrics(for: item.trackID)
            try await embedMetadataOrCleanup(for: item, lyrics: lyrics, into: destinationURL)
        } else {
            let sourceMetadataItems = await loadMetadataItems(at: item.sourceURL, trackID: item.trackID) ?? []
            let metadataPresent = await hasCatalogComment(
                in: sourceMetadataItems,
                expectedTrackID: item.trackID,
                fileName: item.sourceURL.lastPathComponent,
            )
            // The receiver only imports lyrics embedded in the file, so lyrics
            // fetched or edited after the download must be embedded again.
            let cachedLyrics = lyricsCacheStore?.lyrics(for: item.trackID).nilIfEmpty
            let embeddedLyrics = await EmbeddedMetadataReader().extractLyrics(from: sourceMetadataItems)
            let cachedLyricsDiffer = cachedLyrics.map {
                Self.lyricsComparisonKey($0) != embeddedLyrics.map(Self.lyricsComparisonKey)
            } ?? false
            if metadataPresent, !cachedLyricsDiffer {
                AppLog.info(self, "prepareItemWithMetadata skipped embed (metadata present) trackID=\(item.trackID)")
            } else {
                AppLog.info(
                    self,
                    "prepareItemWithMetadata embedding metadata trackID=\(item.trackID) albumID=\(item.albumID ?? "nil") metadataPresent=\(metadataPresent) cachedLyricsDiffer=\(cachedLyricsDiffer) hasArtworkURL=\(item.artworkURL != nil) title='\(sanitizedLogText(item.title, maxLength: 40))' artist='\(sanitizedLogText(item.artistName, maxLength: 40))'",
                )
                // A re-embed rewrites the catalog comment, so carry over the
                // artwork URL the download wrote; the receiver repairs
                // missing artwork from it.
                let preservedArtworkURL = metadataPresent && item.artworkURL == nil
                    ? await commentArtworkURL(in: sourceMetadataItems, fileName: item.sourceURL.lastPathComponent)
                    : nil
                try await embedMetadataOrCleanup(
                    for: item,
                    lyrics: cachedLyrics ?? embeddedLyrics,
                    preservedArtworkURL: preservedArtworkURL,
                    keepUntouchedOnFailure: metadataPresent,
                    into: destinationURL,
                )
            }
        }

        let asset = AVURLAsset(url: destinationURL)
        let duration = try await asset.load(.duration)
        let entry = SyncManifestEntry(
            trackID: item.trackID,
            albumID: item.albumID,
            title: item.title,
            artistName: item.artistName,
            albumTitle: item.albumName ?? String(localized: "Unknown Album"),
            durationSeconds: max(duration.seconds, 0),
            fileExtension: destinationURL.pathExtension.lowercased(),
        )
        return PreparedTrack(entry: entry, fileURL: destinationURL)
    }

    func embedMetadataOrCleanup(
        for item: SongExportItem,
        lyrics: String?,
        preservedArtworkURL: URL? = nil,
        keepUntouchedOnFailure: Bool = false,
        into destinationURL: URL,
    ) async throws {
        do {
            try await embedMetadata(
                for: item,
                lyrics: lyrics,
                preservedArtworkURL: preservedArtworkURL,
                into: destinationURL,
            )
        } catch {
            if keepUntouchedOnFailure {
                try Task.checkCancellation()
                if !(error is CancellationError) {
                    // The untouched copy still carries its catalog comment, so
                    // it imports fine; only the lyrics update is lost.
                    AppLog.warning(
                        self,
                        "prepareItemWithMetadata lyrics update failed, sending file as-is trackID=\(item.trackID) error=\(error.localizedDescription)",
                    )
                    return
                }
            }
            AppLog.error(
                self,
                "prepareItemWithMetadata embed failed trackID=\(item.trackID) error=\(error.localizedDescription)",
            )
            removeSyncItemIfExists(at: destinationURL, owner: self, context: "cleanupPreparedFile")
            throw error
        }
    }

    /// `preservedArtworkURL` only goes into the catalog comment; artwork is
    /// fetched for `item.artworkURL` alone.
    func embedMetadata(
        for item: SongExportItem,
        lyrics: String?,
        preservedArtworkURL: URL? = nil,
        into destinationURL: URL,
    ) async throws {
        var exportInfo = ExportMetadataProcessor.ExportInfo(
            trackID: item.trackID,
            albumID: item.albumID,
            artworkURL: item.artworkURL ?? preservedArtworkURL,
            lyrics: lyrics,
            title: item.title,
            artistName: item.artistName,
            albumName: item.albumName,
        )
        try ExportMetadataProcessor.validateExportInfo(exportInfo)

        if exportInfo.artworkData == nil,
           let artworkURL = item.artworkURL
        {
            do {
                exportInfo.artworkData = try await DownloadArtworkProcessor.cachedArtworkData(
                    trackID: item.trackID,
                    artworkURL: artworkURL,
                    locations: paths,
                    session: .shared,
                )
            } catch {
                AppLog.warning(
                    self,
                    "prepareItemWithMetadata artwork fetch failed trackID=\(item.trackID) error=\(error.localizedDescription)",
                )
            }
            AppLog.verbose(
                self,
                "prepareItemWithMetadata artwork fetch trackID=\(item.trackID) bytes=\(exportInfo.artworkData?.count ?? 0)",
            )
        }

        do {
            try await ExportMetadataProcessor.embedExportMetadata(exportInfo, into: destinationURL)
        } catch DownloadArtworkProcessor.ProcessingError.exportTimedOut {
            // A busy or briefly suspended device can outlast the timeout on a
            // healthy file, so give the export one more try.
            try Task.checkCancellation()
            AppLog.warning(self, "prepareItemWithMetadata embed timed out, retrying trackID=\(item.trackID)")
            try await ExportMetadataProcessor.embedExportMetadata(exportInfo, into: destinationURL)
        }
        AppLog.info(self, "prepareItemWithMetadata embed succeeded trackID=\(item.trackID)")
    }

    func loadMetadataItems(at fileURL: URL, trackID: String) async -> [AVMetadataItem]? {
        do {
            return try await AVMetadataHelper.collectMetadataItems(from: AVURLAsset(url: fileURL))
        } catch {
            AppLog.verbose(
                self,
                "loadMetadataItems failed trackID=\(trackID) file=\(fileURL.lastPathComponent) error=\(error.localizedDescription)",
            )
            return nil
        }
    }

    func hasCatalogComment(
        in items: [AVMetadataItem],
        expectedTrackID: String,
        fileName: String,
    ) async -> Bool {
        var commentCount = 0
        var sawMismatchedTrackID: String?
        var sawInvalidAlbumID: String?
        var sawJSONFailure = false
        for item in items where item.identifier == .iTunesMetadataUserComment {
            commentCount += 1
            guard let value = try? await item.load(.stringValue),
                  let data = value.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                sawJSONFailure = true
                continue
            }
            guard let trackID = json["trackID"] as? String else {
                sawJSONFailure = true
                continue
            }
            guard trackID == expectedTrackID else {
                sawMismatchedTrackID = trackID
                continue
            }
            guard let albumID = json["albumID"] as? String, albumID.isCatalogID else {
                sawInvalidAlbumID = json["albumID"] as? String ?? "nil"
                continue
            }
            AppLog.verbose(
                self,
                "sourceHasCatalogComment match trackID=\(expectedTrackID) albumID=\(albumID) file=\(fileName)",
            )
            return true
        }
        AppLog.verbose(
            self,
            "sourceHasCatalogComment no match trackID=\(expectedTrackID) totalMetadataItems=\(items.count) commentItems=\(commentCount) jsonFailure=\(sawJSONFailure) mismatchedTrackID=\(sawMismatchedTrackID ?? "nil") invalidAlbumID=\(sawInvalidAlbumID ?? "nil") file=\(fileName)",
        )
        return false
    }

    func commentArtworkURL(in items: [AVMetadataItem], fileName: String) async -> URL? {
        for item in items where AVMetadataHelper.isComment(item) {
            do {
                guard let comment = try await item.load(.stringValue),
                      let artworkURL = TrackArtworkRepairService.embeddedArtworkURL(fromComment: comment)
                else {
                    continue
                }
                return artworkURL
            } catch {
                AppLog.warning(self, "commentArtworkURL read failed file=\(fileName) error=\(error.localizedDescription)")
            }
        }
        return nil
    }

    func copyExportSource(_ sourceURL: URL, to destinationURL: URL) throws {
        assert(!Thread.isMainThread)
        do {
            try FileManager.default.linkItem(at: sourceURL, to: destinationURL)
        } catch {
            AppLog.verbose(
                self,
                "copyExportSource linkItem failed, falling back to copy file=\(sourceURL.lastPathComponent) error=\(error.localizedDescription)",
            )
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        }
    }

    func uniquePreparedFileName(
        baseName: String,
        fileExtension: String,
        fallbackTrackID: String,
        usedFileNames: inout Set<String>,
    ) -> String {
        let sanitizedBaseName = Self.fileSystemSafeBaseName(baseName, fallback: fallbackTrackID)
        var audioFileName = "\(sanitizedBaseName).\(fileExtension)"
        var suffix = 2
        while usedFileNames.contains(audioFileName.lowercased()) {
            audioFileName = "\(sanitizedBaseName) \(suffix).\(fileExtension)"
            suffix += 1
        }
        usedFileNames.insert(audioFileName.lowercased())
        return audioFileName
    }

    /// Whether a song that failed to prepare failed because its file cannot
    /// be read or played. Only those are reported as unreadable and offered
    /// for removal; a healthy file that hit a timeout or a file-name limit is
    /// not.
    func sourceIsUnreadable(at fileURL: URL) async -> Bool {
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
            return true
        }
        do {
            let (isReadable, isPlayable) = try await AVURLAsset(url: fileURL).load(.isReadable, .isPlayable)
            return !(isReadable && isPlayable)
        } catch {
            AppLog.warning(self, "sourceIsUnreadable load failed file=\(fileURL.lastPathComponent) error=\(error.localizedDescription)")
            return true
        }
    }

    static func lyricsComparisonKey(_ lyrics: String) -> String {
        lyrics
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
