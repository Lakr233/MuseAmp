//
//  ArtistEntity.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents
import Foundation
import MuseAmpDatabaseKit

/// An artist in the library, by its `ArtistIdentity` key. The unknown
/// artist is never one.
@available(iOS 17.0, *)
nonisolated struct ArtistEntity: AppEntity, Equatable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Artist")
    }

    static var defaultQuery: ArtistEntityQuery {
        ArtistEntityQuery()
    }

    let id: String
    let name: String
    let songCount: Int

    init(id: String, name: String, songCount: Int) {
        self.id = id
        self.name = name
        self.songCount = songCount
    }

    init(artist: LibraryArtist) {
        self.init(id: artist.key, name: artist.name, songCount: artist.songCount)
    }

    /// "1 song" in the singular; the catalog has no plural variants.
    private var songCountText: LocalizedStringResource {
        songCount == 1 ? "1 song" : "\(songCount) songs"
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: songCountText,
            image: DisplayRepresentation.Image(systemName: "music.mic"),
        )
    }
}

@available(iOS 17.0, *)
nonisolated struct ArtistEntityQuery: EntityStringQuery {
    init() {}

    @MainActor
    func entities(for identifiers: [String]) async throws -> [ArtistEntity] {
        try await IntentLibraryLookup.load().artists(keys: identifiers).map(ArtistEntity.init(artist:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [ArtistEntity] {
        try await IntentLibraryLookup.load().artists(matching: string).map(ArtistEntity.init(artist:))
    }

    @MainActor
    func suggestedEntities() async throws -> [ArtistEntity] {
        try await IntentLibraryLookup.load().suggestedArtists().map(ArtistEntity.init(artist:))
    }
}
