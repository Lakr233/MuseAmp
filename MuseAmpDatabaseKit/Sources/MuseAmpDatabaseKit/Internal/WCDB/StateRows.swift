//
//  StateRows.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
@preconcurrency import WCDBSwift

struct DownloadJobRow: Codable, TableCodable {
    static let tableName = "download_jobs"

    var jobID: String
    var trackID: String
    var albumID: String
    var targetRelativePath: String
    var sourceURL: String?
    var title: String
    var artistName: String
    var albumTitle: String?
    var artworkURL: String?
    var status: String
    var progress: Double
    var retryCount: Int
    var errorMessage: String?
    var createdAt: Date
    var updatedAt: Date

    init(from model: DownloadJob) {
        jobID = model.jobID
        trackID = model.trackID
        albumID = model.albumID
        targetRelativePath = model.targetRelativePath
        sourceURL = model.sourceURL
        title = model.title
        artistName = model.artistName
        albumTitle = model.albumTitle
        artworkURL = model.artworkURL
        status = model.status.rawValue
        progress = model.progress
        retryCount = model.retryCount
        errorMessage = model.errorMessage
        createdAt = model.createdAt
        updatedAt = model.updatedAt
    }

    func toModel() -> DownloadJob {
        DownloadJob(
            jobID: jobID,
            trackID: trackID,
            albumID: albumID,
            targetRelativePath: targetRelativePath,
            sourceURL: sourceURL,
            title: title,
            artistName: artistName,
            albumTitle: albumTitle,
            artworkURL: artworkURL,
            status: DownloadJobStatus(rawValue: status) ?? .queued,
            progress: progress,
            retryCount: retryCount,
            errorMessage: errorMessage,
            createdAt: createdAt,
            updatedAt: updatedAt,
        )
    }

    enum CodingKeys: String, CodingTableKey {
        typealias Root = DownloadJobRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(jobID, isPrimary: true, isNotNull: true, isUnique: true)
            BindColumnConstraint(trackID, isNotNull: true, defaultTo: "")
            BindColumnConstraint(albumID, isNotNull: true, defaultTo: "")
            BindColumnConstraint(targetRelativePath, isNotNull: true, defaultTo: "")
            BindColumnConstraint(title, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistName, isNotNull: true, defaultTo: "")
            BindColumnConstraint(status, isNotNull: true, defaultTo: DownloadJobStatus.queued.rawValue)
            BindColumnConstraint(progress, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(retryCount, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(createdAt, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(updatedAt, isNotNull: true, defaultTo: 0)

            BindIndex(trackID, namedWith: "_download_track_index")
            BindIndex(status, namedWith: "_download_status_index")
            BindIndex(updatedAt, namedWith: "_download_updated_index")
        }

        case jobID = "job_id"
        case trackID = "track_id"
        case albumID = "album_id"
        case targetRelativePath = "target_relative_path"
        case sourceURL = "source_url"
        case title
        case artistName = "artist_name"
        case albumTitle = "album_title"
        case artworkURL = "artwork_url"
        case status
        case progress
        case retryCount = "retry_count"
        case errorMessage = "error_message"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct PlaylistRow: Codable, TableCodable {
    static let tableName = "playlists"

    var playlistID: String
    var name: String
    var coverImageData: Data?
    var createdAt: Date
    var updatedAt: Date

    init(from model: Playlist) {
        playlistID = model.id.uuidString
        name = model.name
        coverImageData = model.coverImageData
        createdAt = model.createdAt
        updatedAt = model.updatedAt
    }

    func toModel(entries: [PlaylistEntry]) -> Playlist {
        Playlist(
            id: UUID(uuidString: playlistID) ?? UUID(),
            name: name,
            coverImageData: coverImageData,
            entries: entries,
            createdAt: createdAt,
            updatedAt: updatedAt,
        )
    }

    enum CodingKeys: String, CodingTableKey {
        typealias Root = PlaylistRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(playlistID, isPrimary: true, isNotNull: true, isUnique: true)
            BindColumnConstraint(name, isNotNull: true, defaultTo: "")
            BindColumnConstraint(createdAt, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(updatedAt, isNotNull: true, defaultTo: 0)

            BindIndex(updatedAt, namedWith: "_playlist_updated_index")
        }

        case playlistID = "playlist_id"
        case name
        case coverImageData = "cover_image_data"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct PlaylistEntryRow: Codable, TableCodable {
    static let tableName = "playlist_entries"

    var entryID: String
    var playlistID: String
    var trackID: String
    var title: String
    var artistName: String
    var albumID: String?
    var albumTitle: String?
    var artworkURL: String?
    var durationMillis: Int?
    var trackNumber: Int?
    var lyrics: String?
    var position: Int
    var createdAt: Date

    init(
        entry: PlaylistEntry,
        playlistID: UUID,
        position: Int,
        createdAt: Date = .init(),
    ) {
        entryID = entry.entryID
        self.playlistID = playlistID.uuidString
        trackID = entry.trackID
        title = entry.title
        artistName = entry.artistName
        albumID = entry.albumID
        albumTitle = entry.albumTitle
        artworkURL = entry.artworkURL
        durationMillis = entry.durationMillis
        trackNumber = entry.trackNumber
        lyrics = entry.lyrics
        self.position = position
        self.createdAt = createdAt
    }

    func toModel() -> PlaylistEntry {
        PlaylistEntry(
            entryID: entryID,
            trackID: trackID,
            title: title,
            artistName: artistName,
            albumID: albumID,
            albumTitle: albumTitle,
            artworkURL: artworkURL,
            durationMillis: durationMillis,
            trackNumber: trackNumber,
            lyrics: lyrics,
        )
    }

    enum CodingKeys: String, CodingTableKey {
        typealias Root = PlaylistEntryRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            BindColumnConstraint(entryID, isPrimary: true, isNotNull: true, isUnique: true)
            BindColumnConstraint(playlistID, isNotNull: true, defaultTo: "")
            BindColumnConstraint(trackID, isNotNull: true, defaultTo: "")
            BindColumnConstraint(title, isNotNull: true, defaultTo: "")
            BindColumnConstraint(artistName, isNotNull: true, defaultTo: "")
            BindColumnConstraint(position, isNotNull: true, defaultTo: 0)
            BindColumnConstraint(createdAt, isNotNull: true, defaultTo: 0)

            BindIndex(playlistID, namedWith: "_playlist_entry_playlist_index")
            BindIndex(trackID, namedWith: "_playlist_entry_track_index")
        }

        case entryID = "entry_id"
        case playlistID = "playlist_id"
        case trackID = "track_id"
        case title
        case artistName = "artist_name"
        case albumID = "album_id"
        case albumTitle = "album_title"
        case artworkURL = "artwork_url"
        case durationMillis = "duration_millis"
        case trackNumber = "track_number"
        case lyrics
        case position
        case createdAt = "created_at"
    }
}

/// A `playlist_entries` row without the `lyrics` column. Every read and
/// in-place update goes through it, so stored lyrics are neither loaded nor
/// rewritten. Read-only mapping: never pass it to `create(table:of:)`.
struct PlaylistEntryListRow: Codable, TableCodable, Equatable {
    var entryID: String
    var playlistID: String
    var trackID: String
    var title: String
    var artistName: String
    var albumID: String?
    var albumTitle: String?
    var artworkURL: String?
    var durationMillis: Int?
    var trackNumber: Int?
    var position: Int
    var createdAt: Date

    init(entry: PlaylistEntry, playlistID: String, position: Int, createdAt: Date) {
        entryID = entry.entryID
        self.playlistID = playlistID
        trackID = entry.trackID
        title = entry.title
        artistName = entry.artistName
        albumID = entry.albumID
        albumTitle = entry.albumTitle
        artworkURL = entry.artworkURL
        durationMillis = entry.durationMillis
        trackNumber = entry.trackNumber
        self.position = position
        self.createdAt = createdAt
    }

    func toModel() -> PlaylistEntry {
        PlaylistEntry(
            entryID: entryID,
            trackID: trackID,
            title: title,
            artistName: artistName,
            albumID: albumID,
            albumTitle: albumTitle,
            artworkURL: artworkURL,
            durationMillis: durationMillis,
            trackNumber: trackNumber,
        )
    }

    /// The columns an in-place update writes, and their values.
    static let updatableProperties: [Properties] = [
        .trackID, .title, .artistName, .albumID, .albumTitle, .artworkURL, .durationMillis, .trackNumber, .position,
    ]

    var updatableValues: [(any ColumnEncodable)?] {
        [trackID, title, artistName, albumID, albumTitle, artworkURL, durationMillis, trackNumber, position]
    }

    enum CodingKeys: String, CodingTableKey {
        typealias Root = PlaylistEntryListRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self)

        case entryID = "entry_id"
        case playlistID = "playlist_id"
        case trackID = "track_id"
        case title
        case artistName = "artist_name"
        case albumID = "album_id"
        case albumTitle = "album_title"
        case artworkURL = "artwork_url"
        case durationMillis = "duration_millis"
        case trackNumber = "track_number"
        case position
        case createdAt = "created_at"
    }
}

extension PlaylistEntry {
    func withEntryID(_ entryID: String) -> PlaylistEntry {
        guard entryID != self.entryID else {
            return self
        }
        return PlaylistEntry(
            entryID: entryID,
            trackID: trackID,
            title: title,
            artistName: artistName,
            albumID: albumID,
            albumTitle: albumTitle,
            artworkURL: artworkURL,
            durationMillis: durationMillis,
            trackNumber: trackNumber,
            lyrics: lyrics,
        )
    }
}
