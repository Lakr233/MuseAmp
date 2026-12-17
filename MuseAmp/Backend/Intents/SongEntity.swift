//
//  SongEntity.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents
import Foundation
import MuseAmpDatabaseKit

/// A song in the library, by its track ID. Found by title, artist or
/// album; never put in Spotlight (see `AppIntentsSystemSync`).
@available(iOS 17.0, *)
nonisolated struct SongEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Song")
    }

    static var defaultQuery: SongEntityQuery {
        SongEntityQuery()
    }

    let id: String
    let title: String
    /// "" for an unknown artist.
    let artistName: String
    let albumTitle: String

    init(id: String, title: String, artistName: String, albumTitle: String) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.albumTitle = albumTitle
    }

    init(song: LibrarySongRow) {
        self.init(
            id: song.trackID,
            title: song.title,
            artistName: ArtistIdentity.isUnknownPlaceholder(song.artistName) ? "" : song.artistName,
            albumTitle: song.albumTitle,
        )
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: artistName.isEmpty ? "Unknown Artist" : "\(artistName)",
            image: DisplayRepresentation.Image(systemName: "music.note"),
        )
    }
}

@available(iOS 17.0, *)
nonisolated struct SongEntityQuery: EntityStringQuery {
    init() {}

    @MainActor
    func entities(for identifiers: [String]) async throws -> [SongEntity] {
        try await IntentLibraryLookup.load().songs(ids: identifiers).map(SongEntity.init(song:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [SongEntity] {
        try await IntentLibraryLookup.load().songs(matching: string).map(SongEntity.init(song:))
    }

    @MainActor
    func suggestedEntities() async throws -> [SongEntity] {
        try await IntentLibraryLookup.load().suggestedSongs().map(SongEntity.init(song:))
    }
}
