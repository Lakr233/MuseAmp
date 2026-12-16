//
//  CatalogCacheMerge.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Field rules shared by every write: a filled value never yields to an
/// empty one. Text is empty when blank, numbers when nil or not positive,
/// lists when empty.
enum CatalogFieldMerge {
    static func text(_ preferred: String?, _ fallback: String?) -> String? {
        if let preferred, !isBlank(preferred) {
            return preferred
        }
        if let fallback, !isBlank(fallback) {
            return fallback
        }
        return nil
    }

    static func number(_ preferred: Int?, _ fallback: Int?) -> Int? {
        if let preferred, preferred > 0 {
            return preferred
        }
        if let fallback, fallback > 0 {
            return fallback
        }
        return nil
    }

    static func list<T>(_ preferred: [T], _ fallback: [T]) -> [T] {
        preferred.isEmpty ? fallback : preferred
    }

    static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

extension CatalogAlbumRecord {
    /// This record's filled fields, with empty ones taken from `other`.
    func filling(from other: CatalogAlbumRecord) -> CatalogAlbumRecord {
        CatalogAlbumRecord(
            albumID: albumID,
            title: CatalogFieldMerge.text(title, other.title) ?? "",
            artistName: CatalogFieldMerge.text(artistName, other.artistName) ?? "",
            artistID: CatalogFieldMerge.text(artistID, other.artistID),
            artists: CatalogFieldMerge.list(artists, other.artists),
            coverArtID: CatalogFieldMerge.text(coverArtID, other.coverArtID),
            year: CatalogFieldMerge.number(year, other.year),
            genre: CatalogFieldMerge.text(genre, other.genre),
            songCount: CatalogFieldMerge.number(songCount, other.songCount),
            durationSeconds: CatalogFieldMerge.number(durationSeconds, other.durationSeconds),
            sortName: CatalogFieldMerge.text(sortName, other.sortName),
        )
    }

    /// Text for stored search matching: title, artist and credited names.
    var searchFields: [String] {
        [title, artistName] + artists.map(\.name)
    }
}

extension CatalogSongRecord {
    func filling(from other: CatalogSongRecord) -> CatalogSongRecord {
        CatalogSongRecord(
            songID: songID,
            title: CatalogFieldMerge.text(title, other.title) ?? "",
            artistName: CatalogFieldMerge.text(artistName, other.artistName) ?? "",
            artistID: CatalogFieldMerge.text(artistID, other.artistID),
            artists: CatalogFieldMerge.list(artists, other.artists),
            albumID: CatalogFieldMerge.text(albumID, other.albumID),
            albumTitle: CatalogFieldMerge.text(albumTitle, other.albumTitle),
            trackNumber: CatalogFieldMerge.number(trackNumber, other.trackNumber),
            discNumber: CatalogFieldMerge.number(discNumber, other.discNumber),
            durationSeconds: CatalogFieldMerge.number(durationSeconds, other.durationSeconds),
            year: CatalogFieldMerge.number(year, other.year),
            genre: CatalogFieldMerge.text(genre, other.genre),
            coverArtID: CatalogFieldMerge.text(coverArtID, other.coverArtID),
        )
    }

    var searchFields: [String] {
        [title, artistName, albumTitle ?? ""] + artists.map(\.name)
    }
}

extension CatalogArtistRecord {
    func filling(from other: CatalogArtistRecord) -> CatalogArtistRecord {
        CatalogArtistRecord(
            artistID: artistID,
            name: CatalogFieldMerge.text(name, other.name) ?? "",
            coverArtID: CatalogFieldMerge.text(coverArtID, other.coverArtID),
            albumCount: CatalogFieldMerge.number(albumCount, other.albumCount),
            sortName: CatalogFieldMerge.text(sortName, other.sortName),
        )
    }

    var searchFields: [String] {
        [name]
    }
}

/// How a full list answer (an album's songs, an artist's albums) relates to
/// what is stored. DATA 10.7.
enum CatalogListAnswer: Equatable {
    /// At least as many items as the server's own count, or no count and a
    /// non-empty list: the stored list is replaced.
    case complete
    /// Fewer items than the server's count: the answer's items first, then
    /// stored items missing from it.
    case partial
    /// No items: the stored list is left alone, whatever the count says.
    /// A server glitch must not empty a list, and an album with no songs
    /// has nothing to show either way.
    case empty

    static func classify(expectedCount: Int?, receivedCount: Int) -> CatalogListAnswer {
        guard receivedCount > 0 else {
            return .empty
        }
        guard let expectedCount, expectedCount > 0 else {
            return .complete
        }
        return receivedCount >= expectedCount ? .complete : .partial
    }

    /// The list to store for this answer.
    func merged(received: [String], stored: [String]) -> [String] {
        switch self {
        case .complete:
            return received
        case .partial:
            let receivedSet = Set(received)
            return received + stored.filter { !receivedSet.contains($0) }
        case .empty:
            return stored
        }
    }
}

enum CatalogCreditCoding {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static func encode(_ credits: [CatalogArtistCreditRecord]) -> String? {
        guard !credits.isEmpty, let data = try? encoder.encode(credits) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ json: String?) -> [CatalogArtistCreditRecord] {
        guard let json, let data = json.data(using: .utf8) else {
            return []
        }
        return (try? JSONDecoder().decode([CatalogArtistCreditRecord].self, from: data)) ?? []
    }
}

// MARK: - Rows and records

extension CatalogAlbumRow {
    var record: CatalogAlbumRecord {
        CatalogAlbumRecord(
            albumID: albumID,
            title: title,
            artistName: artistName,
            artistID: artistID,
            artists: CatalogCreditCoding.decode(artistsJSON),
            coverArtID: coverArtID,
            year: year,
            genre: genre,
            songCount: songCount,
            durationSeconds: durationSeconds,
            sortName: sortName,
        )
    }

    /// The row for `record`, keeping this row's bookkeeping columns.
    func replacingContent(with record: CatalogAlbumRecord) -> CatalogAlbumRow {
        var row = self
        row.title = record.title
        row.artistName = record.artistName
        row.artistID = record.artistID
        row.artistKey = ArtistIdentity.key(for: record.artistName)
        row.artistsJSON = CatalogCreditCoding.encode(record.artists)
        row.coverArtID = record.coverArtID
        row.year = record.year
        row.genre = record.genre
        row.songCount = record.songCount
        row.durationSeconds = record.durationSeconds
        row.sortName = record.sortName
        return row
    }

    static func new(_ record: CatalogAlbumRecord, server: String, now: Double) -> CatalogAlbumRow {
        CatalogAlbumRow(
            serverKey: server,
            albumID: record.albumID,
            title: "",
            artistName: "",
            artistKey: "",
            isComplete: false,
            state: CatalogEntityState.present.rawValue,
            accessedAt: now,
        ).replacingContent(with: record)
    }

    /// Equal content, ignoring when it was fetched, seen or read.
    func hasSameContent(as other: CatalogAlbumRow) -> Bool {
        record == other.record && isComplete == other.isComplete && state == other.state
    }
}

extension CatalogSongRow {
    var record: CatalogSongRecord {
        CatalogSongRecord(
            songID: songID,
            title: title,
            artistName: artistName,
            artistID: artistID,
            artists: CatalogCreditCoding.decode(artistsJSON),
            albumID: albumID,
            albumTitle: albumTitle,
            trackNumber: trackNumber,
            discNumber: discNumber,
            durationSeconds: durationSeconds,
            year: year,
            genre: genre,
            coverArtID: coverArtID,
        )
    }

    func replacingContent(with record: CatalogSongRecord) -> CatalogSongRow {
        var row = self
        row.title = record.title
        row.artistName = record.artistName
        row.artistID = record.artistID
        row.artistKey = ArtistIdentity.key(for: record.artistName)
        row.artistsJSON = CatalogCreditCoding.encode(record.artists)
        row.albumID = record.albumID
        row.albumTitle = record.albumTitle
        row.trackNumber = record.trackNumber
        row.discNumber = record.discNumber
        row.durationSeconds = record.durationSeconds
        row.year = record.year
        row.genre = record.genre
        row.coverArtID = record.coverArtID
        return row
    }

    static func new(_ record: CatalogSongRecord, server: String, now: Double) -> CatalogSongRow {
        CatalogSongRow(
            serverKey: server,
            songID: record.songID,
            title: "",
            artistName: "",
            artistKey: "",
            state: CatalogEntityState.present.rawValue,
            accessedAt: now,
        ).replacingContent(with: record)
    }

    func hasSameContent(as other: CatalogSongRow) -> Bool {
        record == other.record && state == other.state
    }
}

extension CatalogArtistRow {
    var record: CatalogArtistRecord {
        CatalogArtistRecord(
            artistID: artistID,
            name: name,
            coverArtID: coverArtID,
            albumCount: albumCount,
            sortName: sortName,
        )
    }

    func replacingContent(with record: CatalogArtistRecord) -> CatalogArtistRow {
        var row = self
        row.name = record.name
        row.artistKey = ArtistIdentity.key(for: record.name)
        row.coverArtID = record.coverArtID
        row.albumCount = record.albumCount
        row.sortName = record.sortName
        return row
    }

    static func new(_ record: CatalogArtistRecord, server: String, now: Double) -> CatalogArtistRow {
        CatalogArtistRow(
            serverKey: server,
            artistID: record.artistID,
            name: "",
            artistKey: "",
            isComplete: false,
            state: CatalogEntityState.present.rawValue,
            accessedAt: now,
        ).replacingContent(with: record)
    }

    func hasSameContent(as other: CatalogArtistRow) -> Bool {
        record == other.record && isComplete == other.isComplete && state == other.state
    }
}

extension Double? {
    var catalogDate: Date? {
        map { Date(timeIntervalSince1970: $0) }
    }
}
