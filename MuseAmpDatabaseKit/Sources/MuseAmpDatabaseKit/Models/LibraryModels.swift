//
//  LibraryModels.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

public struct LibrarySummary: Sendable, Codable, Hashable {
    public let trackCount: Int
    public let albumCount: Int
    public let totalSizeBytes: Int64
    public let totalDurationSeconds: Double
}

/// A file the rebuild identified as invalid or unreadable, enriched with the
/// indexed metadata that was available before the row was dropped so the app
/// can show the user which songs were affected.
public struct RemovedInvalidFile: Sendable, Hashable {
    public let relativePath: String
    public let trackID: String?
    public let title: String?
    public let artistName: String?
    public let reason: String
}

/// A deterministic verdict that an audio file is invalid and safe to prune.
/// Transient failures (I/O errors, locked file protection) must throw other
/// error types so callers keep the file on disk.
public enum AudioFileValidationError: Error, LocalizedError, Sendable, Equatable {
    case unreadable(reason: String)
    case notPlayable(reason: String)
    case durationOutOfRange(TimeInterval)

    public static let minimumDurationSeconds: TimeInterval = 1
    public static let maximumDurationSeconds: TimeInterval = 24 * 60 * 60

    public static func isDurationValid(_ seconds: TimeInterval) -> Bool {
        seconds.isFinite
            && seconds > minimumDurationSeconds
            && seconds < maximumDurationSeconds
    }

    public var errorDescription: String? {
        switch self {
        case let .unreadable(reason):
            String(localized: "Audio file is not readable: \(reason)", bundle: .module)
        case let .notPlayable(reason):
            String(localized: "Audio file cannot be played: \(reason)", bundle: .module)
        case let .durationOutOfRange(seconds):
            String(localized: "Audio duration \(Int(seconds)) seconds is outside the supported range", bundle: .module)
        }
    }
}

public struct AlbumGroup: Sendable, Codable, Hashable, Identifiable {
    public var id: String {
        albumID
    }

    public let albumID: String
    public let albumTitle: String
    public let artistName: String
    public let albumArtistName: String?
    public let trackCount: Int
    public let artworkTrackID: String?
    public let totalDurationSeconds: Double
    public let latestModifiedAt: Date?

    public init(
        albumID: String,
        albumTitle: String,
        artistName: String,
        albumArtistName: String? = nil,
        trackCount: Int,
        artworkTrackID: String? = nil,
        totalDurationSeconds: Double,
        latestModifiedAt: Date? = nil,
    ) {
        self.albumID = albumID
        self.albumTitle = albumTitle
        self.artistName = artistName
        self.albumArtistName = albumArtistName
        self.trackCount = trackCount
        self.artworkTrackID = artworkTrackID
        self.totalDurationSeconds = totalDurationSeconds
        self.latestModifiedAt = latestModifiedAt
    }
}
