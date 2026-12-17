//
//  ImportedTrackMetadata.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

public struct ImportedTrackMetadata: Sendable, Codable, Hashable {
    public let trackID: String
    public let albumID: String
    public let title: String
    public let artistName: String
    public let albumTitle: String
    public let albumArtistName: String?
    public let durationSeconds: TimeInterval?
    public let trackNumber: Int?
    public let discNumber: Int?
    public let genreName: String?
    public let composerName: String?
    public let releaseDate: String?
    public let lyrics: String?
    public let sourceKind: TrackSourceKind
    /// Main performers as the source lists them (the server's `artists[]`,
    /// a multi-value tag), in order. Nil: the source has no list, so the
    /// stored list (if any) is kept and the text is parsed.
    public let artistCredits: [String]?
    /// The same for the album artist (the server's `albumArtists[]`).
    public let albumArtistCredits: [String]?

    public init(
        trackID: String,
        albumID: String,
        title: String,
        artistName: String,
        albumTitle: String,
        albumArtistName: String? = nil,
        durationSeconds: TimeInterval? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        genreName: String? = nil,
        composerName: String? = nil,
        releaseDate: String? = nil,
        lyrics: String? = nil,
        sourceKind: TrackSourceKind,
        artistCredits: [String]? = nil,
        albumArtistCredits: [String]? = nil,
    ) {
        self.trackID = trackID
        self.albumID = albumID
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.albumArtistName = albumArtistName
        self.durationSeconds = durationSeconds
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.genreName = genreName
        self.composerName = composerName
        self.releaseDate = releaseDate
        self.lyrics = lyrics
        self.sourceKind = sourceKind
        self.artistCredits = artistCredits
        self.albumArtistCredits = albumArtistCredits
    }
}
