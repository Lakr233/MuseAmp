//
//  ResponseModels.swift
//  SubsonicClientKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

public struct ResourceList<Resource: Sendable>: Sendable {
    public let href: String?
    public let next: String?
    public let data: [Resource]

    public init(href: String?, next: String?, data: [Resource]) {
        self.href = href
        self.next = next
        self.data = data
    }
}

public typealias AlbumResponse = ResourceList<CatalogAlbum>

public extension AlbumResponse {
    var firstAlbum: CatalogAlbum? {
        data.first
    }
}

public typealias SongResponse = ResourceList<CatalogSong>

public extension SongResponse {
    var firstSong: CatalogSong? {
        data.first
    }
}

public typealias ArtistResponse = ResourceList<CatalogArtist>

public extension ArtistResponse {
    var firstArtist: CatalogArtist? {
        data.first
    }
}

public enum SearchType: String, Sendable {
    case song
    case album
    case artist
}

/// How many results of one type a `search3` request asks for, and from
/// where. A zero count leaves the type out.
public struct SearchPageWindow: Hashable, Sendable {
    public let count: Int
    public let offset: Int

    public init(count: Int, offset: Int = 0) {
        self.count = max(0, count)
        self.offset = max(0, offset)
    }

    public static let none = SearchPageWindow(count: 0)
}

public struct SearchResponse: Sendable {
    public let results: SearchResults
}

public struct SearchResults: Sendable {
    public let songs: ResourceList<CatalogSong>?
    public let albums: ResourceList<CatalogAlbum>?
    public let artists: ResourceList<CatalogArtist>?
}

public struct LyricsResponse: Hashable, Sendable {
    public let lyrics: String
}

public struct PlaybackInfo: Hashable, Sendable {
    public let playbackURL: String
    public let size: Int64
    public let title: String
    public let artist: String
    public let artistID: String
    public let album: String
    public let albumID: String
    public let codec: String

    public init(
        playbackURL: String,
        size: Int64,
        title: String,
        artist: String,
        artistID: String,
        album: String,
        albumID: String,
        codec: String,
    ) {
        self.playbackURL = playbackURL
        self.size = size
        self.title = title
        self.artist = artist
        self.artistID = artistID
        self.album = album
        self.albumID = albumID
        self.codec = codec
    }
}
