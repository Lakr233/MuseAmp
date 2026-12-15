//
//  CatalogModels.swift
//  SubsonicClientKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

public struct CatalogAlbum: Hashable, Sendable, Identifiable {
    public let id: String
    public let type: String
    public let href: String?
    public let attributes: CatalogAlbumAttributes
    public let relationships: CatalogAlbumRelationships?

    public init(
        id: String,
        type: String,
        href: String?,
        attributes: CatalogAlbumAttributes,
        relationships: CatalogAlbumRelationships?,
    ) {
        self.id = id
        self.type = type
        self.href = href
        self.attributes = attributes
        self.relationships = relationships
    }

    public static func == (lhs: CatalogAlbum, rhs: CatalogAlbum) -> Bool {
        lhs.id == rhs.id && lhs.type == rhs.type
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(type)
    }
}

public struct CatalogAlbumAttributes: Hashable, Sendable {
    public let artistName: String
    public let name: String
    public let trackCount: Int?
    public let releaseDate: String?
    public let recordLabel: String?
    public let copyright: String?
    public let genreNames: [String]?
    public let contentRating: String?
    public let audioTraits: [String]?
    public let artwork: Artwork?

    public init(
        artistName: String,
        name: String,
        trackCount: Int? = nil,
        releaseDate: String? = nil,
        recordLabel: String? = nil,
        copyright: String? = nil,
        genreNames: [String]? = nil,
        audioTraits: [String]? = nil,
        contentRating: String? = nil,
        artwork: Artwork? = nil,
    ) {
        self.artistName = artistName
        self.name = name
        self.trackCount = trackCount
        self.releaseDate = releaseDate
        self.recordLabel = recordLabel
        self.copyright = copyright
        self.genreNames = genreNames
        self.audioTraits = audioTraits
        self.contentRating = contentRating
        self.artwork = artwork
    }
}

public struct CatalogAlbumRelationships: Sendable {
    public let artists: ResourceList<CatalogArtist>?
    public let tracks: ResourceList<CatalogSong>?

    public init(
        artists: ResourceList<CatalogArtist>? = nil,
        tracks: ResourceList<CatalogSong>? = nil,
    ) {
        self.artists = artists
        self.tracks = tracks
    }
}

public struct CatalogSong: Hashable, Sendable, Identifiable {
    public let id: String
    public let type: String
    public let href: String?
    public let attributes: CatalogSongAttributes
    public let relationships: CatalogSongRelationships?

    public init(
        id: String,
        type: String,
        href: String?,
        attributes: CatalogSongAttributes,
        relationships: CatalogSongRelationships?,
    ) {
        self.id = id
        self.type = type
        self.href = href
        self.attributes = attributes
        self.relationships = relationships
    }

    public static func == (lhs: CatalogSong, rhs: CatalogSong) -> Bool {
        lhs.id == rhs.id && lhs.type == rhs.type
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(type)
    }
}

public struct CatalogSongAttributes: Hashable, Sendable {
    public let name: String
    public let artistName: String
    public let albumName: String?
    public let durationInMillis: Int?
    public let trackNumber: Int?
    public let discNumber: Int?
    public let releaseDate: String?
    public let composerName: String?
    public let contentRating: String?
    public let hasLyrics: Bool?
    public let artwork: Artwork?

    public init(
        name: String,
        artistName: String,
        albumName: String? = nil,
        durationInMillis: Int? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        releaseDate: String? = nil,
        composerName: String? = nil,
        contentRating: String? = nil,
        hasLyrics: Bool? = nil,
        artwork: Artwork? = nil,
    ) {
        self.name = name
        self.artistName = artistName
        self.albumName = albumName
        self.durationInMillis = durationInMillis
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.releaseDate = releaseDate
        self.composerName = composerName
        self.contentRating = contentRating
        self.hasLyrics = hasLyrics
        self.artwork = artwork
    }
}

public struct CatalogSongRelationships: Sendable {
    public let artists: ResourceList<CatalogArtist>?
    public let albums: ResourceList<CatalogAlbum>?
}

public struct CatalogArtist: Hashable, Sendable {
    public let id: String
    public let type: String
    public let href: String?
    public let attributes: CatalogArtistAttributes

    public static func == (lhs: CatalogArtist, rhs: CatalogArtist) -> Bool {
        lhs.id == rhs.id && lhs.type == rhs.type
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(type)
    }
}

public struct CatalogArtistAttributes: Hashable, Sendable {
    public let name: String
    public let artwork: Artwork?
}

public struct Artwork: Hashable, Sendable {
    public let width: Int?
    public let height: Int?
    public let url: String?

    public init(width: Int?, height: Int?, url: String?) {
        self.width = width
        self.height = height
        self.url = url
    }

    public static func resolvedURLString(
        from rawURL: String,
        width: Int,
        height: Int,
    ) -> String {
        let resolved = rawURL
            .replacingOccurrences(of: "{w}", with: "\(width)")
            .replacingOccurrences(of: "{h}", with: "\(height)")

        guard var components = URLComponents(string: resolved),
              let queryItems = components.queryItems,
              queryItems.isEmpty == false
        else {
            return resolved
        }

        let filteredItems = queryItems.filter { item in
            guard item.name == "size" else {
                return true
            }

            let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return value != "{w}" && value != "{h}"
        }

        components.queryItems = filteredItems.isEmpty ? nil : filteredItems
        return components.string ?? resolved
    }

    public func imageURL(width: Int = 160, height: Int = 160) -> URL? {
        guard let url, url.isEmpty == false else {
            return nil
        }

        let resolvedURL = Self.resolvedURLString(
            from: url,
            width: width,
            height: height,
        )
        return URL(string: resolvedURL)
    }
}
