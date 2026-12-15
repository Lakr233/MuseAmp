//
//  ExportMetadataProcessor.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

@preconcurrency import AVFoundation
import Foundation
import MuseAmpDatabaseKit

enum ExportMetadataProcessor {
    nonisolated struct ExportInfo: Sendable {
        let trackID: String
        let albumID: String?
        var artworkURL: URL?
        var artworkData: Data?
        var lyrics: String?
        var title: String?
        var artistName: String?
        var albumName: String?
        /// Written as the M4A `aART` atom, which is where
        /// `EmbeddedMetadataReader` reads it back. When nil, the file keeps
        /// whatever album artist it already has.
        var albumArtistName: String?
        /// Written as the M4A `trkn` / `disk` atoms, only when the file has
        /// no track or disc number of its own, so a total it carries is kept.
        var trackNumber: Int?
        var discNumber: Int?
    }

    nonisolated enum ExportError: LocalizedError {
        case invalidTrackID(String)
        case invalidAlbumID(String, String?)
        case missingTitle(String)
        case missingArtist(String)
        case verificationFailed(String, reason: String)

        var errorDescription: String? {
            switch self {
            case let .invalidTrackID(id):
                "Invalid track ID: \(id)"
            case let .invalidAlbumID(trackID, albumID):
                "Invalid or missing album ID '\(albumID ?? "nil")' for track \(trackID)"
            case let .missingTitle(trackID):
                "Missing title for track \(trackID)"
            case let .missingArtist(trackID):
                "Missing artist for track \(trackID)"
            case let .verificationFailed(trackID, reason):
                "Metadata verification failed for track \(trackID): \(reason)"
            }
        }
    }

    private nonisolated static let logger = "ExportMetadataProcessor"

    static func embedExportMetadata(
        _ info: ExportInfo,
        into fileURL: URL,
        timeout: TimeInterval = DownloadArtworkProcessor.defaultExportTimeout,
    ) async throws {
        AppLog.verbose(logger, "start trackID=\(info.trackID) file=\(fileURL.lastPathComponent)")
        do {
            try await DownloadArtworkProcessor.rewriteMetadata(in: fileURL, timeout: timeout) { existingMetadata in
                await buildExportMetadata(for: info, existing: existingMetadata)
            }
            AppLog.info(logger, "success trackID=\(info.trackID)")
        } catch {
            AppLog.warning(logger, "export failed trackID=\(info.trackID) error=\(error.localizedDescription)")
            throw error
        }
    }

    /// Validates that the ExportInfo has all required fields for a complete
    /// metadata embed (trackID, albumID, title, artistName must be present).
    nonisolated static func validateExportInfo(_ info: ExportInfo) throws {
        guard info.trackID.isCatalogID else {
            AppLog.error(logger, "validateExportInfo invalid trackID='\(info.trackID)'")
            throw ExportError.invalidTrackID(info.trackID)
        }
        guard let albumID = info.albumID, albumID.isCatalogID else {
            AppLog.error(logger, "validateExportInfo missing or invalid albumID trackID=\(info.trackID) albumID='\(info.albumID ?? "nil")'")
            throw ExportError.invalidAlbumID(info.trackID, info.albumID)
        }
        guard let title = info.title, !title.isEmpty else {
            AppLog.error(logger, "validateExportInfo missing title trackID=\(info.trackID)")
            throw ExportError.missingTitle(info.trackID)
        }
        guard let artist = info.artistName, !artist.isEmpty else {
            AppLog.error(logger, "validateExportInfo missing artistName trackID=\(info.trackID)")
            throw ExportError.missingArtist(info.trackID)
        }
        AppLog.verbose(logger, "validateExportInfo passed trackID=\(info.trackID) albumID=\(albumID) title='\(sanitizedLogText(title, maxLength: 40))' artist='\(sanitizedLogText(artist, maxLength: 40))'")
    }

    /// Reads back the file metadata and verifies the embedded comment JSON
    /// contains valid trackID and albumID catalog IDs.
    static func verifyEmbeddedMetadata(in fileURL: URL, expectedTrackID: String) async throws {
        AppLog.verbose(logger, "verifyEmbeddedMetadata start trackID=\(expectedTrackID) file=\(fileURL.lastPathComponent)")
        let asset = AVURLAsset(url: fileURL)
        guard await (try? asset.load(.isReadable)) == true else {
            AppLog.error(logger, "verifyEmbeddedMetadata asset not readable trackID=\(expectedTrackID)")
            throw ExportError.verificationFailed(expectedTrackID, reason: "file not readable after export")
        }
        let items = try await AVMetadataHelper.collectMetadataItems(from: asset)
        AppLog.verbose(logger, "verifyEmbeddedMetadata loaded \(items.count) metadata item(s) trackID=\(expectedTrackID)")

        for item in items where AVMetadataHelper.isComment(item) {
            guard let value = try? await item.load(.stringValue),
                  let data = value.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                continue
            }
            guard let trackID = json["trackID"] as? String, trackID.isCatalogID,
                  let albumID = json["albumID"] as? String, albumID.isCatalogID
            else {
                let raw = sanitizedLogText(value, maxLength: 120)
                AppLog.error(logger, "verifyEmbeddedMetadata comment JSON missing valid IDs trackID=\(expectedTrackID) raw='\(raw)'")
                throw ExportError.verificationFailed(expectedTrackID, reason: "comment JSON missing valid trackID/albumID")
            }
            AppLog.verbose(logger, "verifyEmbeddedMetadata passed trackID=\(trackID) albumID=\(albumID)")
            return
        }
        AppLog.error(logger, "verifyEmbeddedMetadata no comment metadata found trackID=\(expectedTrackID)")
        throw ExportError.verificationFailed(expectedTrackID, reason: "no comment metadata item found in exported file")
    }
}

private extension ExportMetadataProcessor {
    static let replacedIdentifiers: Set<AVMetadataIdentifier> = [
        .commonIdentifierTitle,
        .iTunesMetadataSongName,
        .commonIdentifierArtist,
        .iTunesMetadataArtist,
        .commonIdentifierAlbumName,
        .iTunesMetadataAlbum,
    ]

    static func buildExportMetadata(
        for info: ExportInfo,
        existing existingMetadata: [AVMetadataItem],
    ) async -> [AVMetadataItem] {
        let hasExistingArtwork = await AVMetadataHelper.containsArtwork(in: existingMetadata)
        let replacesAlbumArtist = info.albumArtistName.nilIfEmpty != nil
        var metadata = existingMetadata.filter { item in
            !AVMetadataHelper.isComment(item)
                && !AVMetadataHelper.isLyrics(item)
                && item.identifier.map { !replacedIdentifiers.contains($0) } ?? true
                && !(replacesAlbumArtist && AVMetadataHelper.albumArtistTag.priority(of: item) != nil)
        }

        metadata.append(commentMetadataItem(for: info))
        if let lyrics = info.lyrics, !lyrics.isEmpty {
            metadata.append(AVMetadataHelper.metadataItem(.iTunesMetadataLyrics, value: lyrics as NSString))
        }
        metadata.append(contentsOf: standardMetadataItems(for: info))

        if await AVMetadataHelper.trackNumber(in: existingMetadata) == nil,
           let trackNumber = info.trackNumber, trackNumber > 0
        {
            metadata.append(positionMetadataItem(.iTunesMetadataTrackNumber, position: trackNumber, byteCount: 8))
        }
        if await AVMetadataHelper.discNumber(in: existingMetadata) == nil,
           let discNumber = info.discNumber, discNumber > 0
        {
            metadata.append(positionMetadataItem(.iTunesMetadataDiscNumber, position: discNumber, byteCount: 6))
        }

        if !hasExistingArtwork, let artworkData = info.artworkData {
            AppLog.info(logger, "embedding artwork trackID=\(info.trackID) size=\(artworkData.count)")
            metadata.append(contentsOf: DownloadArtworkProcessor.artworkMetadataItems(data: artworkData))
        }

        AppLog.verbose(logger, "exporting trackID=\(info.trackID) metadataCount=\(metadata.count)")
        return metadata
    }

    static func commentMetadataItem(for info: ExportInfo) -> AVMetadataItem {
        var payload: [String: Any] = [
            "v": 1,
            "trackID": info.trackID,
        ]
        if let albumID = info.albumID {
            payload["albumID"] = albumID
        }
        if let artworkURL = info.artworkURL {
            payload["artworkURL"] = artworkURL.absoluteString
        }

        let jsonData = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
        let jsonString = String(data: jsonData, encoding: .utf8) ?? "{}"
        return AVMetadataHelper.metadataItem(.iTunesMetadataUserComment, value: jsonString as NSString)
    }

    /// `trkn` (8 bytes) and `disk` (6 bytes): two reserved bytes, the
    /// position as a big-endian UInt16, then a total, left 0 because it is
    /// unknown here.
    static func positionMetadataItem(
        _ identifier: AVMetadataIdentifier,
        position: Int,
        byteCount: Int,
    ) -> AVMetadataItem {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let clamped = UInt16(clamping: position)
        bytes[2] = UInt8(clamped >> 8)
        bytes[3] = UInt8(clamped & 0xFF)
        return AVMetadataHelper.metadataItem(
            identifier,
            value: Data(bytes) as NSData,
            dataType: kCMMetadataBaseDataType_RawData,
        )
    }

    static func standardMetadataItems(for info: ExportInfo) -> [AVMetadataItem] {
        let fields: [(String?, [AVMetadataIdentifier])] = [
            (info.title, [.commonIdentifierTitle, .iTunesMetadataSongName]),
            (info.artistName, [.commonIdentifierArtist, .iTunesMetadataArtist]),
            (info.albumName, [.commonIdentifierAlbumName, .iTunesMetadataAlbum]),
            (info.albumArtistName, [.iTunesMetadataAlbumArtist]),
        ]
        return fields.flatMap { value, identifiers in
            guard let text = value.nilIfEmpty else {
                return [AVMetadataItem]()
            }
            return identifiers.map { AVMetadataHelper.metadataItem($0, value: text as NSString) }
        }
    }
}
