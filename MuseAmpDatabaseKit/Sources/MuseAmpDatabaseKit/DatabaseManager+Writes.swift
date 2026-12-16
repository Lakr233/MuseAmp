//
//  DatabaseManager+Writes.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

extension DatabaseManager {
    @DatabaseActor
    func rebuildIndex(
        pruneInvalidFiles: Bool,
        forceArtwork: Bool = false,
        pruneOrphanCaches: Bool = true,
        progressCallback: (@Sendable (Int, Int) -> Void)? = nil,
    ) async throws -> LibraryCommandResult {
        let indexStore = try requireIndexStore()

        let result = try await libraryScanner().rebuildIndexFromDisk(
            pruneInvalidFiles: pruneInvalidFiles,
            forceArtwork: forceArtwork,
            pruneOrphanCaches: pruneOrphanCaches,
            progressCallback: progressCallback,
        )
        recordBrowseTouch(result.touch)
        try indexStore.setSchemaVersions(
            schema: DatabaseFormat.indexSchemaVersion,
            format: DatabaseFormat.indexFormatVersion,
        )
        if !result.transientFailureRelativePaths.isEmpty {
            logger.warning("DatabaseManager", "rebuild skipped \(result.transientFailureRelativePaths.count) file(s) after transient inspect failures; they remain on disk for the next rebuild")
        }
        recordChange { $0.isFullReload = true }
        flushChanges()
        eventSubject.send(
            .indexRebuildFinished(
                scanned: result.scanned,
                upserted: result.upserted,
                deleted: result.deleted,
            ),
        )
        return .rebuild(
            scanned: result.scanned,
            upserted: result.upserted,
            deleted: result.deleted,
            removedInvalidFiles: result.removedInvalidFiles,
        )
    }

    @DatabaseActor
    func ingestAudioFile(url: URL, metadata: ImportedTrackMetadata) async throws
        -> AudioTrackRecord
    {
        let indexStore = try requireIndexStore()
        let stateStore = try requireStateStore()

        let inputExtension = url.pathExtension.nilIfEmpty ?? "m4a"
        // Inspect before moving: a file that fails validation never enters the
        // library, the source stays intact, and any previously ingested copy at
        // the destination is not destroyed by the move.
        let inspection = try await dependencies.inspectAudioFile(url)
        let moved = try fileManager.moveToLibrary(
            from: url,
            trackID: metadata.trackID,
            albumID: metadata.albumID,
            fileExtension: inputExtension,
        )
        let attributes = try FileManager.default.attributesOfItem(atPath: moved.finalURL.path)
        let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modifiedAt = attributes[.modificationDate] as? Date ?? .init()

        let wroteArtwork = inspection.embeddedArtwork != nil
        if let artwork = inspection.embeddedArtwork {
            try? cacheCoordinator.writeArtwork(data: artwork, trackID: metadata.trackID)
            eventSubject.send(.artworkCacheChanged(trackIDs: [metadata.trackID]))
        }
        let lyrics = metadata.lyrics.nilIfEmpty ?? inspection.metadata.lyrics.nilIfEmpty
        if let lyrics {
            try? cacheCoordinator.writeLyrics(text: lyrics, trackID: metadata.trackID)
        }

        let existing = try indexStore.track(byID: metadata.trackID)
        let sources: [String: TrackSourceCreditsUpdate] = metadata.artistCredits == nil && metadata.albumArtistCredits == nil
            ? [:]
            : [metadata.trackID: TrackSourceCreditsUpdate(
                artistNames: metadata.artistCredits,
                albumArtistNames: metadata.albumArtistCredits,
            )]
        // Values the caller does not know (a download the server sent without
        // them) come from the file's own tags.
        let record = AudioTrackRecord.from(
            metadata: metadata,
            fallback: inspection.metadata,
            trackID: metadata.trackID,
            albumID: metadata.albumID,
            fileExtension: inputExtension,
            relativePath: moved.relativePath,
            fileSizeBytes: fileSize,
            fileModifiedAt: modifiedAt,
            hasEmbeddedLyrics: lyrics != nil,
            hasEmbeddedArtwork: inspection.embeddedArtwork != nil,
            createdAt: existing?.createdAt,
        )
        let touch = try indexStore.applyTrackWrites(upserts: [record], sources: sources)
        recordBrowseTouch(touch)
        recordChange { change in
            if existing == nil {
                change.insertTracks([metadata.trackID])
            } else {
                change.updateTracks([metadata.trackID])
            }
            change.albumIDs.insert(metadata.albumID)
            if let previousAlbumID = existing?.albumID {
                change.albumIDs.insert(previousAlbumID)
            }
            if wroteArtwork {
                change.artworkTrackIDs.insert(metadata.trackID)
            }
        }
        try stateStore.deleteDownload(trackID: metadata.trackID)
        eventSubject.send(
            .tracksChanged(
                inserted: existing == nil ? [metadata.trackID] : [],
                updated: existing == nil ? [] : [metadata.trackID],
                deleted: [],
            ),
        )
        return record
    }

    func removeTrackSynchronously(trackID: String) throws {
        let indexStore = try requireIndexStore()
        guard let track = try indexStore.track(byID: trackID) else {
            return
        }
        try fileManager.removeTrackFile(relativePath: track.relativePath)
        cacheCoordinator.removeTrackCaches(trackID: trackID)
        let touch = try indexStore.deleteTracks(trackIDs: [trackID])
        recordBrowseTouch(touch)
        recordChange { change in
            change.deleteTracks([trackID])
            change.albumIDs.insert(track.albumID)
            change.artworkTrackIDs.insert(trackID)
        }
        eventSubject.send(.tracksChanged(inserted: [], updated: [], deleted: [trackID]))
        eventSubject.send(.artworkCacheChanged(trackIDs: [trackID]))
    }

    /// Removes many tracks: each file first (a track whose file cannot be
    /// removed keeps its row and is logged), then the rows in one
    /// transaction, then the caches. Reports one change and delivers it when
    /// done.
    func removeTracksSynchronously(trackIDs: [String]) throws {
        let indexStore = try requireIndexStore()
        let tracks = try indexStore.tracks(byIDs: trackIDs)
        guard !tracks.isEmpty else {
            return
        }
        var removable: [AudioTrackRecord] = []
        for track in tracks.values {
            do {
                try fileManager.removeTrackFile(relativePath: track.relativePath)
                removable.append(track)
            } catch {
                logger.error("DatabaseManager", "removeTracks kept trackID=\(track.trackID) error=\(error.localizedDescription)")
            }
        }
        guard !removable.isEmpty else {
            return
        }
        let removedIDs = removable.map(\.trackID)
        let touch = try indexStore.deleteTracks(trackIDs: removedIDs)
        recordBrowseTouch(touch)
        for trackID in removedIDs {
            cacheCoordinator.removeTrackCaches(trackID: trackID)
        }
        recordChange { change in
            change.deleteTracks(removedIDs)
            change.albumIDs.formUnion(removable.map(\.albumID))
            change.artworkTrackIDs.formUnion(removedIDs)
        }
        flushChanges()
        eventSubject.send(.tracksChanged(inserted: [], updated: [], deleted: removedIDs.sorted()))
        eventSubject.send(.artworkCacheChanged(trackIDs: Set(removedIDs)))
    }
}
