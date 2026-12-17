//
//  AlbumEntity.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents
import Foundation
import MuseAmpDatabaseKit

/// An album in the library, by its album ID.
@available(iOS 17.0, *)
nonisolated struct AlbumEntity: AppEntity, Equatable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Album")
    }

    static var defaultQuery: AlbumEntityQuery {
        AlbumEntityQuery()
    }

    let id: String
    let title: String
    /// "" for an unknown artist.
    let artistName: String

    init(id: String, title: String, artistName: String) {
        self.id = id
        self.title = title
        self.artistName = artistName
    }

    init(album: AlbumGroup) {
        self.init(
            id: album.albumID,
            title: album.albumTitle,
            artistName: Self.artistName(of: album),
        )
    }

    /// The album artist when it names one, else the songs' artist; never a
    /// stored "Unknown Artist" placeholder.
    static func artistName(of album: AlbumGroup) -> String {
        let name = album.albumArtistName?.nilIfEmpty ?? album.artistName
        return ArtistIdentity.isUnknownPlaceholder(name) ? "" : name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: title.isEmpty ? "Unknown Album" : "\(title)",
            subtitle: artistName.isEmpty ? "Unknown Artist" : "\(artistName)",
            image: DisplayRepresentation.Image(systemName: "square.stack"),
        )
    }
}

@available(iOS 17.0, *)
nonisolated struct AlbumEntityQuery: EntityStringQuery {
    init() {}

    @MainActor
    func entities(for identifiers: [String]) async throws -> [AlbumEntity] {
        try await IntentLibraryLookup.load().albums(ids: identifiers).map(AlbumEntity.init(album:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [AlbumEntity] {
        try await IntentLibraryLookup.load().albums(matching: string).map(AlbumEntity.init(album:))
    }

    @MainActor
    func suggestedEntities() async throws -> [AlbumEntity] {
        try await IntentLibraryLookup.load().suggestedAlbums().map(AlbumEntity.init(album:))
    }
}
