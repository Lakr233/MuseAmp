//
//  PlaylistEntity.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents
import Foundation
import MuseAmpDatabaseKit

/// A playlist, Liked Songs included, by its persistent ID.
@available(iOS 17.0, *)
nonisolated struct PlaylistEntity: AppEntity, Equatable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Playlist")
    }

    static var defaultQuery: PlaylistEntityQuery {
        PlaylistEntityQuery()
    }

    let id: UUID
    let name: String
    let songCount: Int

    init(id: UUID, name: String, songCount: Int) {
        self.id = id
        self.name = name
        self.songCount = songCount
    }

    init(playlist: Playlist) {
        self.init(id: playlist.id, name: playlist.name, songCount: playlist.songs.count)
    }

    /// "1 song" in the singular; the catalog has no plural variants.
    private var songCountText: LocalizedStringResource {
        songCount == 1 ? "1 song" : "\(songCount) songs"
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: songCountText,
            image: DisplayRepresentation.Image(systemName: id == Playlist.likedSongsPlaylistID ? "heart.fill" : "music.note.list"),
        )
    }
}

@available(iOS 17.0, *)
nonisolated struct PlaylistEntityQuery: EntityStringQuery {
    init() {}

    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [PlaylistEntity] {
        try await IntentLibraryLookup.load().playlists(ids: identifiers).map(PlaylistEntity.init(playlist:))
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlaylistEntity] {
        try await IntentLibraryLookup.load().playlists(matching: string).map(PlaylistEntity.init(playlist:))
    }

    @MainActor
    func suggestedEntities() async throws -> [PlaylistEntity] {
        try await IntentLibraryLookup.load().suggestedPlaylists().map(PlaylistEntity.init(playlist:))
    }
}
