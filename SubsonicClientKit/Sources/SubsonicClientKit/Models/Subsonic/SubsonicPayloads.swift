//
//  SubsonicPayloads.swift
//  SubsonicClientKit
//
//  Created by @Lakr233 on 2026/04/14.
//

import Foundation

struct SubsonicResponse<Payload: Decodable>: Decodable {
    let payload: Payload?
    let status: String
    let error: SubsonicError?

    private enum RootKeys: String, CodingKey {
        case response = "subsonic-response"
    }

    private enum ResponseKeys: String, CodingKey {
        case status
        case error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: RootKeys.self)
        let nestedDecoder = try container.superDecoder(forKey: .response)
        let responseContainer = try nestedDecoder.container(keyedBy: ResponseKeys.self)
        status = try responseContainer.decode(String.self, forKey: .status)
        error = try responseContainer.decodeIfPresent(SubsonicError.self, forKey: .error)
        payload = try Payload(from: nestedDecoder)
    }
}

struct SubsonicError: Decodable, Sendable {
    let code: Int?
    let message: String?
}

struct SubsonicSearchResultPayload: Decodable {
    let searchResult: SubsonicSearchResult?

    private enum CodingKeys: String, CodingKey {
        case searchResult = "searchResult3"
    }
}

struct SubsonicSearchResult: Sendable {
    let songs: [SubsonicSong]
    let albums: [SubsonicAlbum]
    let artists: [SubsonicArtist]
}

extension SubsonicSearchResult: Decodable {
    private enum CodingKeys: String, CodingKey {
        case songs = "song"
        case albums = "album"
        case artists = "artist"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        songs = try container.decodeIfPresent([SubsonicSong].self, forKey: .songs) ?? []
        albums = try container.decodeIfPresent([SubsonicAlbum].self, forKey: .albums) ?? []
        artists = try container.decodeIfPresent([SubsonicArtist].self, forKey: .artists) ?? []
    }
}

struct SubsonicAlbumPayload: Decodable {
    let album: SubsonicAlbum?
}

struct SubsonicAlbum: Decodable, Sendable {
    let id: String
    let name: String
    let artist: String?
    let artistId: String?
    let coverArt: String?
    let songCount: Int?
    let year: Int?
    let genre: String?
    let songs: [SubsonicSong]

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case artist
        case artistId
        case coverArt
        case songCount
        case year
        case genre
        case songs = "song"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeLossyString(forKey: .id)
        name = try container.decodeLossyString(forKey: .name)
        artist = container.decodeLossyStringIfPresent(forKey: .artist)
        artistId = container.decodeLossyStringIfPresent(forKey: .artistId)
        coverArt = container.decodeLossyStringIfPresent(forKey: .coverArt)
        songCount = container.decodeLossyIntegerIfPresent(forKey: .songCount)
        year = container.decodeLossyIntegerIfPresent(forKey: .year)
        genre = container.decodeLossyStringIfPresent(forKey: .genre)
        songs = try container.decodeIfPresent([SubsonicSong].self, forKey: .songs) ?? []
    }
}

struct SubsonicArtist: Sendable {
    let id: String
    let name: String
    let coverArt: String?
}

extension SubsonicArtist: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case coverArt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeLossyString(forKey: .id)
        name = try container.decodeLossyString(forKey: .name)
        coverArt = container.decodeLossyStringIfPresent(forKey: .coverArt)
    }
}

struct SubsonicSongPayload: Decodable {
    let song: SubsonicSong?
}

struct SubsonicSong: Decodable, Sendable {
    let id: String
    let title: String
    let album: String?
    let albumId: String?
    let artist: String?
    let artistId: String?
    let coverArt: String?
    let duration: Int?
    let track: Int?
    let discNumber: Int?
    let year: Int?
    let suffix: String?
    let contentType: String?
    let size: Int64?

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case album
        case albumId
        case artist
        case artistId
        case coverArt
        case duration
        case track
        case discNumber
        case year
        case suffix
        case contentType
        case size
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeLossyString(forKey: .id)
        title = try container.decodeLossyString(forKey: .title)
        album = container.decodeLossyStringIfPresent(forKey: .album)
        albumId = container.decodeLossyStringIfPresent(forKey: .albumId)
        artist = container.decodeLossyStringIfPresent(forKey: .artist)
        artistId = container.decodeLossyStringIfPresent(forKey: .artistId)
        coverArt = container.decodeLossyStringIfPresent(forKey: .coverArt)
        duration = container.decodeLossyIntegerIfPresent(forKey: .duration)
        track = container.decodeLossyIntegerIfPresent(forKey: .track)
        discNumber = container.decodeLossyIntegerIfPresent(forKey: .discNumber)
        year = container.decodeLossyIntegerIfPresent(forKey: .year)
        suffix = container.decodeLossyStringIfPresent(forKey: .suffix)
        contentType = container.decodeLossyStringIfPresent(forKey: .contentType)
        size = container.decodeLossyIntegerIfPresent(forKey: .size)
    }
}

struct SubsonicLyricsPayload: Decodable {
    let text: String

    private enum CodingKeys: String, CodingKey {
        case lyrics
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        if let value = try? container.decode(String.self, forKey: .lyrics) {
            text = value
            return
        }

        if let lyrics = try? container.decode(SubsonicLyrics.self, forKey: .lyrics) {
            text = lyrics.text
            return
        }

        text = ""
    }
}

struct SubsonicLyrics: Decodable, Sendable {
    let text: String

    private enum CodingKeys: String, CodingKey {
        case value
        case lines = "line"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try container.decodeIfPresent(String.self, forKey: .value) {
            text = value
            return
        }

        let lines = try container.decodeIfPresent([SubsonicLyricsLine].self, forKey: .lines) ?? []
        text = lines.map(\.value).joined(separator: "\n")
    }
}

private struct SubsonicLyricsLine: Decodable {
    let value: String
}
