//
//  LibraryBrowseModels.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Orders of the Songs list. Title, artist and album come with letter
/// sections; the others do not.
public enum LibrarySongOrder: String, Sendable, CaseIterable {
    case title
    case artist
    case album
    case recentlyAdded
    case duration
}

/// Orders of the Albums list. Title and artist come with letter sections.
public enum LibraryAlbumOrder: String, Sendable, CaseIterable {
    case title
    case artist
    case recentlyAdded
    case trackCount
    case duration
}

/// Orders of the Artists list. Name comes with letter sections.
public enum LibraryArtistOrder: String, Sendable, CaseIterable {
    case name
    case recentlyAdded
    case songCount
}

/// Which credits of a track count when songs are scoped to an artist.
public struct ArtistCreditRoles: OptionSet, Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let main = ArtistCreditRoles(rawValue: 1 << 0)
    public static let guest = ArtistCreditRoles(rawValue: 1 << 1)
    public static let alsoOn = ArtistCreditRoles(rawValue: 1 << 2)
    /// Every song that names the artist, guests included.
    public static let pageSongs: ArtistCreditRoles = [.main, .alsoOn, .guest]

    var roles: [ArtistCreditRole] {
        var result: [ArtistCreditRole] = []
        if contains(.main) {
            result.append(.main)
        }
        if contains(.guest) {
            result.append(.guest)
        }
        if contains(.alsoOn) {
            result.append(.alsoOn)
        }
        return result
    }

    var roleValues: [Int] {
        roles.map(\.rawValue)
    }
}

public enum LibrarySongScope: Sendable, Hashable {
    case all
    case album(id: String)
    case artist(key: String, roles: ArtistCreditRoles = .pageSongs)
}

public enum LibraryAlbumScope: Sendable, Hashable {
    case all
    /// Albums whose album-artist credit names the artist as an owner.
    case ownedBy(artistKey: String)
    /// Albums with a track that names the artist, owned by someone else.
    case appearsOn(artistKey: String)
}

/// A run of rows under one letter of the section index.
public struct LibraryIndexSection: Sendable, Hashable {
    /// "A" … "Z", or "#".
    public let letter: String
    /// Indexes into ``LibraryList/rows``.
    public let range: Range<Int>

    public init(letter: String, range: Range<Int>) {
        self.letter = letter
        self.range = range
    }
}

/// One read of a browse list.
public struct LibraryList<Row: Sendable & Hashable>: Sendable {
    public let rows: [Row]
    /// Contiguous, one per letter, in row order. Empty for orders without
    /// letters, and while the browse index is building.
    public let sections: [LibraryIndexSection]
    /// ``DatabaseManager/changeGeneration`` read before the query. Drop a
    /// result older than a change already applied.
    public let generation: UInt64
    /// False while the browse index is building after an upgrade or a
    /// repair: rows then come from the slower path, sorted by text, without
    /// sections (songs and albums), or are partial (artists).
    public let isComplete: Bool

    public init(rows: [Row], sections: [LibraryIndexSection], generation: UInt64, isComplete: Bool) {
        self.rows = rows
        self.sections = sections
        self.generation = generation
        self.isComplete = isComplete
    }
}

/// The columns a song row shows and plays. Full records come from
/// ``DatabaseManager/tracks(byIDs:)``.
public struct LibrarySongRow: Sendable, Hashable, Identifiable {
    public var id: String {
        trackID
    }

    public let trackID: String
    public let albumID: String
    public let title: String
    public let artistName: String
    public let albumTitle: String
    public let durationSeconds: Double
    /// Library-relative path of the audio file.
    public let relativePath: String

    public init(
        trackID: String,
        albumID: String,
        title: String,
        artistName: String,
        albumTitle: String,
        durationSeconds: Double,
        relativePath: String,
    ) {
        self.trackID = trackID
        self.albumID = albumID
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
        self.durationSeconds = durationSeconds
        self.relativePath = relativePath
    }

    public init(_ record: AudioTrackRecord) {
        self.init(
            trackID: record.trackID,
            albumID: record.albumID,
            title: record.title,
            artistName: record.artistName,
            albumTitle: record.albumTitle,
            durationSeconds: record.durationSeconds,
            relativePath: record.relativePath,
        )
    }
}

/// One artist of the library, from the browse index.
public struct LibraryArtist: Sendable, Hashable, Identifiable {
    public var id: String {
        key
    }

    /// ``ArtistIdentity/key(for:)``; "" for the unknown artist.
    public let key: String
    /// The most frequent spelling; ties go to the most recently added. ""
    /// for the unknown artist: show the localized placeholder.
    public let name: String
    public let kind: ArtistKind
    /// Shown in the Artists list: performers that own an album or are a
    /// main credit of a track, and the unknown artist (last). Guests only
    /// and compilation labels are not listed.
    public let isListed: Bool
    /// Albums it owns.
    public let albumCount: Int
    /// Albums with one of its tracks, owned by someone else.
    public let appearsOnCount: Int
    /// Tracks that name it as main or also-on.
    public let songCount: Int
    /// Tracks that name it as a guest only.
    public let guestSongCount: Int
    /// Cover of its newest own album, else of its newest track with one.
    public let artworkTrackID: String?
    public let latestAddedAt: Date?

    public init(
        key: String,
        name: String,
        kind: ArtistKind,
        isListed: Bool,
        albumCount: Int,
        appearsOnCount: Int,
        songCount: Int,
        guestSongCount: Int,
        artworkTrackID: String?,
        latestAddedAt: Date?,
    ) {
        self.key = key
        self.name = name
        self.kind = kind
        self.isListed = isListed
        self.albumCount = albumCount
        self.appearsOnCount = appearsOnCount
        self.songCount = songCount
        self.guestSongCount = guestSongCount
        self.artworkTrackID = artworkTrackID
        self.latestAddedAt = latestAddedAt
    }
}

/// Everything the local artist page shows, in one read.
public struct LibraryArtistPage: Sendable, Hashable {
    public let artist: LibraryArtist
    /// Year descending (unknown year last), then latest added descending.
    /// At most `albumLimit`; the total is `artist.albumCount`.
    public let ownAlbums: [AlbumGroup]
    /// Same order. At most `albumLimit`; the total is `artist.appearsOnCount`.
    public let appearsOn: [AlbumGroup]
    /// Songs that name the artist (main, also-on and guest) in title order.
    /// At most `songLimit`; the total is `songCount + guestSongCount`.
    public let songs: [LibrarySongRow]
    /// Credits of the songs above, by track ID.
    public let credits: [String: [ArtistCredit]]
    public let generation: UInt64

    public init(
        artist: LibraryArtist,
        ownAlbums: [AlbumGroup],
        appearsOn: [AlbumGroup],
        songs: [LibrarySongRow],
        credits: [String: [ArtistCredit]],
        generation: UInt64,
    ) {
        self.artist = artist
        self.ownAlbums = ownAlbums
        self.appearsOn = appearsOn
        self.songs = songs
        self.credits = credits
        self.generation = generation
    }
}

/// Progress of the browse index (derived albums, artists and keys).
public enum BrowseIndexState: Sendable, Equatable {
    case ready
    case building(completed: Int, total: Int)
}

/// What bootstrap had to repair. Read once after `initialize()`.
public struct DatabaseRecoveryReport: Sendable, Equatable {
    /// The index file was damaged and set aside; an empty index was created.
    /// Run a library rebuild: dates added and server credits come back from
    /// the damaged file where it could still be read.
    public let indexRecreated: Bool
    /// The state file was damaged; playlists and downloads were retrieved as
    /// far as possible (`stateRecoveryScore` < 1 means some were lost).
    public let stateRecovered: Bool
    /// Fraction of the state database WCDB could retrieve, 1 when nothing
    /// was lost or no retrieval ran.
    public let stateRecoveryScore: Double
    /// The index schema upgrade failed for a reason other than damage. The
    /// file is kept as it is, lists use the slower path, and the upgrade is
    /// tried again at the next launch.
    public let indexUpgradeDeferred: Bool

    public init(
        indexRecreated: Bool = false,
        stateRecovered: Bool = false,
        stateRecoveryScore: Double = 1,
        indexUpgradeDeferred: Bool = false,
    ) {
        self.indexRecreated = indexRecreated
        self.stateRecovered = stateRecovered
        self.stateRecoveryScore = stateRecoveryScore
        self.indexUpgradeDeferred = indexUpgradeDeferred
    }

    public static let clean = DatabaseRecoveryReport()
}
