//
//  SubsonicEndpoint.swift
//  SubsonicClientKit
//
//  Created by @Lakr233 on 2026/04/14.
//

import CryptoKit
import Foundation

enum SubsonicAuthenticationMode: Sendable {
    case token
    case plain
}

struct SubsonicAuthorization: Sendable {
    let username: String
    let password: String
    let mode: SubsonicAuthenticationMode
    let tokenSalt: String

    var queryItems: [URLQueryItem] {
        var items = [URLQueryItem(name: "u", value: username)]
        switch mode {
        case .token:
            items.append(URLQueryItem(name: "t", value: Self.md5Hex(password + tokenSalt)))
            items.append(URLQueryItem(name: "s", value: tokenSalt))
        case .plain:
            items.append(URLQueryItem(name: "p", value: password))
        }
        return items
    }

    private static func md5Hex(_ value: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

enum SubsonicEndpoint: Sendable {
    case ping
    case search(query: String, type: SearchType, limit: Int, offset: Int)
    /// One `search3` request for songs, albums and artists together. A zero
    /// count leaves that type out.
    case searchCatalog(query: String, songs: SearchPageWindow, albums: SearchPageWindow, artists: SearchPageWindow)
    case album(id: String)
    case artist(id: String)
    case song(id: String)
    case lyrics(id: String)
    case stream(id: String)
    case coverArt(id: String)

    private static let apiVersion = "1.16.1"
    private static let clientName = "museamp"

    var cacheIdentifier: String {
        switch self {
        case .ping:
            "ping"
        case let .search(query, type, limit, offset):
            "search:\(type.rawValue):\(query):\(limit):\(offset)"
        case let .searchCatalog(query, songs, albums, artists):
            "search-catalog:\(query):\(songs.count):\(songs.offset):\(albums.count):\(albums.offset):\(artists.count):\(artists.offset)"
        case let .album(id):
            "album:\(id)"
        case let .artist(id):
            "artist:\(id)"
        case let .song(id):
            "song:\(id)"
        case let .lyrics(id):
            "lyrics:\(id)"
        case let .stream(id):
            "stream:\(id)"
        case let .coverArt(id):
            "cover-art:\(id)"
        }
    }

    func url(baseURL: URL, authorization: SubsonicAuthorization) throws -> URL {
        guard
            var components = URLComponents(
                url: baseURL.appendingPathComponent("\(actionName).view"),
                resolvingAgainstBaseURL: false,
            )
        else {
            throw APIError.invalidRequest
        }

        components.queryItems = fixedQueryItems
            + authorization.queryItems
            + requestQueryItems

        guard let url = components.url else {
            throw APIError.invalidRequest
        }
        return url
    }
}

private extension SubsonicEndpoint {
    var actionName: String {
        switch self {
        case .ping:
            "ping"
        case .search, .searchCatalog:
            "search3"
        case .album:
            "getAlbum"
        case .artist:
            "getArtist"
        case .song:
            "getSong"
        case .lyrics:
            "getLyrics"
        case .stream:
            "stream"
        case .coverArt:
            "getCoverArt"
        }
    }

    var fixedQueryItems: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "v", value: Self.apiVersion),
            URLQueryItem(name: "c", value: Self.clientName),
        ]

        switch self {
        case .stream, .coverArt:
            break
        default:
            items.append(URLQueryItem(name: "f", value: "json"))
        }

        return items
    }

    var requestQueryItems: [URLQueryItem] {
        switch self {
        case .ping:
            []
        case let .search(query, type, limit, offset):
            [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "\(type.rawValue)Count", value: "\(limit)"),
                URLQueryItem(name: "\(type.rawValue)Offset", value: "\(offset)"),
            ] + [SearchType.song, .album, .artist]
                .filter { $0 != type }
                .map { URLQueryItem(name: "\($0.rawValue)Count", value: "0") }
        case let .searchCatalog(query, songs, albums, artists):
            [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "songCount", value: "\(songs.count)"),
                URLQueryItem(name: "songOffset", value: "\(songs.offset)"),
                URLQueryItem(name: "albumCount", value: "\(albums.count)"),
                URLQueryItem(name: "albumOffset", value: "\(albums.offset)"),
                URLQueryItem(name: "artistCount", value: "\(artists.count)"),
                URLQueryItem(name: "artistOffset", value: "\(artists.offset)"),
            ]
        case let .album(id), let .artist(id), let .song(id), let .lyrics(id), let .stream(id), let .coverArt(id):
            [URLQueryItem(name: "id", value: id)]
        }
    }
}
