//
//  EmbeddedMetadataReader.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

@preconcurrency import AVFoundation
import Foundation
import MuseAmpDatabaseKit

final nonisolated class EmbeddedMetadataReader: @unchecked Sendable {
    func extractArtwork(from fileURL: URL) async -> Data? {
        let asset = AVURLAsset(url: fileURL)
        guard let items = try? await asset.load(.commonMetadata) else {
            AppLog.warning(self, "extractArtwork unable to load commonMetadata for '\(fileURL.path)'")
            return nil
        }
        for item in items where AVMetadataHelper.isArtwork(item) {
            if let data = try? await item.load(.dataValue), !data.isEmpty {
                return data
            }
            if let value = try? await item.load(.value) as? Data, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// Reads only the album artist, track and disc number tags (and the
    /// free-form totals the backfill checks stored numbers against), without
    /// the playability checks of a full inspection.
    func trackTags(at fileURL: URL) async -> TrackTags {
        let asset = AVURLAsset(url: fileURL)
        let items: [AVMetadataItem]
        do {
            items = try await AVMetadataHelper.collectMetadataItems(from: asset)
        } catch {
            AppLog.warning(self, "trackTags unable to load metadata for '\(fileURL.lastPathComponent)': \(error.localizedDescription)")
            return TrackTags()
        }
        return await TrackTags(
            albumArtistName: AVMetadataHelper.albumArtistName(in: items),
            trackNumber: AVMetadataHelper.trackNumber(in: items),
            discNumber: AVMetadataHelper.discNumber(in: items),
            trackTotal: AVMetadataHelper.trackTotal(in: items),
            discTotal: AVMetadataHelper.discTotal(in: items),
        )
    }

    func extractLyrics(from metadataItems: [AVMetadataItem]) async -> String? {
        await AVMetadataHelper.firstString(in: metadataItems, where: AVMetadataHelper.isLyrics)
    }

    func makeTrackRecord(
        fileURL: URL,
        relativePath: String,
        trackID: String,
        albumID: String?,
        fileSize: Int64,
        modifiedAt: Date,
        asset: AVURLAsset? = nil,
        metadataItems: [AVMetadataItem]? = nil,
    ) async throws -> AudioTrackRecord {
        try validateFileIsReadable(at: fileURL)
        let resolvedAsset = asset ?? AVURLAsset(url: fileURL)
        let durationSeconds = try await validatePlayability(of: resolvedAsset, fileURL: fileURL)
        let resolvedMetadataItems: [AVMetadataItem] = if let metadataItems {
            metadataItems
        } else {
            try await AVMetadataHelper.collectMetadataItems(from: resolvedAsset)
        }
        let fileName = fileURL.deletingPathExtension().lastPathComponent
        let title = await AVMetadataHelper.firstString(
            in: resolvedMetadataItems,
            matching: ["title", "songName"],
            includeRawStringValue: true,
        ) ?? fileName
        let artist = await AVMetadataHelper.firstString(
            in: resolvedMetadataItems,
            matching: ["artist"],
            includeRawStringValue: true,
        ) ?? String(localized: "Unknown Artist")
        let album = await AVMetadataHelper.firstString(
            in: resolvedMetadataItems,
            matching: ["albumName", "album"],
            includeRawStringValue: true,
        ) ?? String(localized: "Unknown Album")

        let albumArtist = await AVMetadataHelper.albumArtistName(in: resolvedMetadataItems)
        let trackNumber = await AVMetadataHelper.trackNumber(in: resolvedMetadataItems)
        let discNumber = await AVMetadataHelper.discNumber(in: resolvedMetadataItems)
        let genre = await AVMetadataHelper.firstString(
            in: resolvedMetadataItems,
            matching: ["genre"],
            includeRawStringValue: true,
        )
        let composer = await AVMetadataHelper.firstString(
            in: resolvedMetadataItems,
            matching: ["composer", "creator"],
            includeRawStringValue: true,
        )
        let releaseDate = await releaseDate(in: resolvedMetadataItems)
        let hasEmbeddedLyrics = await AVMetadataHelper.firstString(
            in: resolvedMetadataItems,
            matching: ["lyrics"],
            includeRawStringValue: true,
        ) != nil
        let hasEmbeddedArtwork = await AVMetadataHelper.containsArtwork(in: resolvedMetadataItems)

        return AudioTrackRecord(
            trackID: trackID,
            albumID: albumID ?? "unknown",
            fileExtension: fileURL.pathExtension,
            relativePath: relativePath,
            fileSizeBytes: fileSize,
            fileModifiedAt: modifiedAt,
            durationSeconds: durationSeconds,
            title: title,
            artistName: artist,
            albumTitle: album,
            albumArtistName: albumArtist,
            trackNumber: trackNumber,
            discNumber: discNumber,
            genreName: genre,
            composerName: composer,
            releaseDate: releaseDate,
            hasEmbeddedLyrics: hasEmbeddedLyrics,
            hasEmbeddedArtwork: hasEmbeddedArtwork,
            sourceKind: .unknown,
            createdAt: .init(),
            updatedAt: .init(),
        )
    }
}

private nonisolated extension EmbeddedMetadataReader {
    /// Opens the file and reads a leading chunk so that pure I/O problems
    /// (missing file, locked file protection) surface as non-validation errors
    /// before any playability verdict is made. Only a successfully opened but
    /// empty file is a deterministic validation failure.
    func validateFileIsReadable(at fileURL: URL) throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let probe = try handle.read(upToCount: 4096)
        guard let probe, !probe.isEmpty else {
            throw AudioFileValidationError.unreadable(reason: "file is empty")
        }
    }

    func validatePlayability(of asset: AVURLAsset, fileURL: URL) async throws -> TimeInterval {
        let isPlayable: Bool
        let duration: CMTime
        do {
            (isPlayable, duration) = try await asset.load(.isPlayable, .duration)
        } catch {
            // The readability probe already passed, so a load failure means the
            // container is not decodable rather than a transient I/O problem.
            AppLog.error(self, "asset properties failed to load for '\(fileURL.lastPathComponent)': \(error.localizedDescription)")
            throw AudioFileValidationError.notPlayable(reason: error.localizedDescription)
        }
        guard isPlayable else {
            AppLog.error(self, "asset is not playable '\(fileURL.lastPathComponent)'")
            throw AudioFileValidationError.notPlayable(reason: "AVURLAsset reports the file is not playable")
        }
        let durationSeconds = CMTimeGetSeconds(duration)
        guard AudioFileValidationError.isDurationValid(durationSeconds) else {
            AppLog.error(self, "asset duration \(durationSeconds)s out of range '\(fileURL.lastPathComponent)'")
            throw AudioFileValidationError.durationOutOfRange(durationSeconds)
        }
        return durationSeconds
    }

    func releaseDate(in items: [AVMetadataItem]) async -> String? {
        if let value = await AVMetadataHelper.firstString(
            in: items,
            matching: ["releaseDate", "creationDate", "date"],
            includeRawStringValue: true,
        ) {
            return value
        }

        for item in items where AVMetadataHelper.matches(item, tokens: ["creationdate", "releasedate", "date"]) {
            if let date = try? await item.load(.dateValue) {
                return ISO8601DateFormatter().string(from: date)
            }
        }
        return nil
    }
}
