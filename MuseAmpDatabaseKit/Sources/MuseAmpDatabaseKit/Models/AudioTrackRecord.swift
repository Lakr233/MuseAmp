//
//  AudioTrackRecord.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

public struct AudioTrackRecord: Sendable, Codable, Hashable, Identifiable {
    public var id: String {
        trackID
    }

    public let trackID: String
    public let albumID: String
    public let fileExtension: String
    public let relativePath: String
    public let fileSizeBytes: Int64
    public let fileModifiedAt: Date
    public let durationSeconds: Double
    public let title: String
    public let artistName: String
    public let albumTitle: String
    public let albumArtistName: String?
    public let trackNumber: Int?
    public let discNumber: Int?
    public let genreName: String?
    public let composerName: String?
    public let releaseDate: String?
    public let hasEmbeddedLyrics: Bool
    public let hasEmbeddedArtwork: Bool
    public let sourceKind: TrackSourceKind
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        trackID: String,
        albumID: String,
        fileExtension: String,
        relativePath: String,
        fileSizeBytes: Int64,
        fileModifiedAt: Date,
        durationSeconds: Double,
        title: String,
        artistName: String,
        albumTitle: String,
        albumArtistName: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        genreName: String? = nil,
        composerName: String? = nil,
        releaseDate: String? = nil,
        hasEmbeddedLyrics: Bool = false,
        hasEmbeddedArtwork: Bool = false,
        sourceKind: TrackSourceKind = .unknown,
        createdAt: Date = .init(),
        updatedAt: Date = .init(),
    ) {
        self.trackID = trackID
        self.albumID = albumID
        self.fileExtension = fileExtension
        self.relativePath = relativePath
        self.fileSizeBytes = fileSizeBytes
        self.fileModifiedAt = fileModifiedAt
        self.durationSeconds = durationSeconds
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.albumArtistName = albumArtistName
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.genreName = genreName
        self.composerName = composerName
        self.releaseDate = releaseDate
        self.hasEmbeddedLyrics = hasEmbeddedLyrics
        self.hasEmbeddedArtwork = hasEmbeddedArtwork
        self.sourceKind = sourceKind
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    static func from(
        metadata: ImportedTrackMetadata,
        fallback: ImportedTrackMetadata? = nil,
        trackID: String,
        albumID: String,
        fileExtension: String,
        relativePath: String,
        fileSizeBytes: Int64,
        fileModifiedAt: Date,
        hasEmbeddedLyrics: Bool,
        hasEmbeddedArtwork: Bool,
        createdAt: Date?,
    ) -> AudioTrackRecord {
        AudioTrackRecord(
            trackID: trackID,
            albumID: albumID,
            fileExtension: fileExtension,
            relativePath: relativePath,
            fileSizeBytes: fileSizeBytes,
            fileModifiedAt: fileModifiedAt,
            durationSeconds: metadata.durationSeconds ?? fallback?.durationSeconds ?? 0,
            title: metadata.title,
            artistName: metadata.artistName,
            albumTitle: metadata.albumTitle,
            albumArtistName: fallback != nil
                ? (metadata.albumArtistName.nilIfEmpty ?? fallback?.albumArtistName.nilIfEmpty)
                : metadata.albumArtistName,
            trackNumber: metadata.trackNumber ?? fallback?.trackNumber,
            discNumber: metadata.discNumber ?? fallback?.discNumber,
            genreName: metadata.genreName,
            composerName: metadata.composerName,
            releaseDate: metadata.releaseDate,
            hasEmbeddedLyrics: hasEmbeddedLyrics,
            hasEmbeddedArtwork: hasEmbeddedArtwork,
            sourceKind: metadata.sourceKind,
            createdAt: createdAt ?? .init(),
            updatedAt: .init(),
        )
    }
}

public extension AudioTrackRecord {
    /// Album order: disc, then track number, then title. Tracks without a
    /// number come after numbered ones; the track ID breaks the last ties so
    /// every list shows the same order.
    static func isInAlbumOrder(_ lhs: AudioTrackRecord, _ rhs: AudioTrackRecord) -> Bool {
        if lhs.discNumber != rhs.discNumber {
            return (lhs.discNumber ?? .max) < (rhs.discNumber ?? .max)
        }
        if lhs.trackNumber != rhs.trackNumber {
            return (lhs.trackNumber ?? .max) < (rhs.trackNumber ?? .max)
        }
        let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
        if titleOrder != .orderedSame {
            return titleOrder == .orderedAscending
        }
        return lhs.trackID < rhs.trackID
    }
}

public extension Sequence<AudioTrackRecord> {
    func sortedInAlbumOrder() -> [AudioTrackRecord] {
        sorted(by: AudioTrackRecord.isInAlbumOrder)
    }
}

public enum TrackSourceKind: String, Sendable, Codable, Hashable {
    case downloaded
    case imported
    case unknown
}

/// Album-level tags of one track, as read from its file or reported by the
/// server. A nil field means the source has no value for it.
public struct TrackTags: Sendable, Hashable {
    public let albumArtistName: String?
    public let trackNumber: Int?
    public let discNumber: Int?
    /// The file's free-form TRACKTOTAL / DISCTOTAL values. Older builds read
    /// these as the track or disc number; the backfill uses them only to
    /// recognize and repair such values.
    public let trackTotal: Int?
    public let discTotal: Int?

    public init(
        albumArtistName: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        trackTotal: Int? = nil,
        discTotal: Int? = nil,
    ) {
        self.albumArtistName = albumArtistName.nilIfEmpty
        self.trackNumber = Self.positive(trackNumber)
        self.discNumber = Self.positive(discNumber)
        self.trackTotal = Self.positive(trackTotal)
        self.discTotal = Self.positive(discTotal)
    }

    public var isEmpty: Bool {
        albumArtistName == nil && trackNumber == nil && discNumber == nil
            && trackTotal == nil && discTotal == nil
    }

    private static func positive(_ value: Int?) -> Int? {
        value.flatMap { $0 > 0 ? $0 : nil }
    }
}
