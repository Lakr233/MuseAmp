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
    /// OpenSubsonic: the album artists, in order.
    let artists: [SubsonicArtistReference]
    let genres: [String]
    let sortName: String?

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
        case artists
        case genres
        case sortName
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
        artists = container.decodeArtistReferences(forKey: .artists)
        genres = container.decodeGenreNames(forKey: .genres)
        sortName = container.decodeLossyStringIfPresent(forKey: .sortName)
    }
}

struct SubsonicArtist: Sendable {
    let id: String
    let name: String
    let coverArt: String?
    var albumCount: Int?
    var sortName: String?
    /// Present only in a `getArtist` answer.
    var albums: [SubsonicAlbum] = []
}

extension SubsonicArtist: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case coverArt
        case albumCount
        case sortName
        case albums = "album"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeLossyString(forKey: .id)
        name = try container.decodeLossyString(forKey: .name)
        coverArt = container.decodeLossyStringIfPresent(forKey: .coverArt)
        albumCount = container.decodeLossyIntegerIfPresent(forKey: .albumCount)
        sortName = container.decodeLossyStringIfPresent(forKey: .sortName)
        // Strict like the songs of an album: a broken entry fails the
        // answer, so an incomplete list is never taken for the whole one.
        albums = try container.decodeIfPresent([SubsonicAlbum].self, forKey: .albums) ?? []
    }
}

struct SubsonicArtistPayload: Decodable {
    let artist: SubsonicArtist?
}

/// One entry of an OpenSubsonic `artists` or `albumArtists` list.
struct SubsonicArtistReference: Decodable, Sendable, Hashable {
    let id: String?
    let name: String

    private enum CodingKeys: String, CodingKey {
        case id
        case name
    }

    init(id: String?, name: String) {
        self.id = id
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.decodeLossyStringIfPresent(forKey: .id).flatMap { $0.isEmpty ? nil : $0 }
        name = try container.decodeLossyString(forKey: .name)
    }
}

private struct SubsonicGenreItem: Decodable {
    let name: String

    private enum CodingKeys: String, CodingKey {
        case name
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeLossyString(forKey: .name)
    }
}

/// Decodes an array element by element, dropping elements that fail.
private struct LossyElement<Element: Decodable>: Decodable {
    let value: Element?

    init(from decoder: Decoder) throws {
        value = try? Element(from: decoder)
    }
}

extension KeyedDecodingContainer {
    /// The elements that decode; a missing key, a non-array value or a
    /// broken element never fails the whole response.
    func decodeLossyArray<Element: Decodable>(of _: Element.Type, forKey key: Key) -> [Element] {
        guard let items = try? decodeIfPresent([LossyElement<Element>].self, forKey: key) else {
            return []
        }
        return items.compactMap(\.value)
    }

    /// OpenSubsonic artist lists, without blank names or repeated entries.
    func decodeArtistReferences(forKey key: Key) -> [SubsonicArtistReference] {
        var seen = Set<SubsonicArtistReference>()
        return decodeLossyArray(of: SubsonicArtistReference.self, forKey: key).filter { reference in
            guard reference.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                return false
            }
            return seen.insert(reference).inserted
        }
    }

    /// OpenSubsonic `genres: [{"name": …}]`.
    func decodeGenreNames(forKey key: Key) -> [String] {
        decodeLossyArray(of: SubsonicGenreItem.self, forKey: key)
            .map(\.name)
            .filter { $0.isEmpty == false }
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
    let genre: String?
    /// OpenSubsonic: every credited artist, in order.
    let artists: [SubsonicArtistReference]
    /// OpenSubsonic: the album artists, in order.
    let albumArtists: [SubsonicArtistReference]
    let genres: [String]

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
        case genre
        case artists
        case albumArtists
        case genres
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
        genre = container.decodeLossyStringIfPresent(forKey: .genre)
        artists = container.decodeArtistReferences(forKey: .artists)
        albumArtists = container.decodeArtistReferences(forKey: .albumArtists)
        genres = container.decodeGenreNames(forKey: .genres)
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
