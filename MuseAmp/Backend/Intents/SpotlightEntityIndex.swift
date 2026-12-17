//
//  SpotlightEntityIndex.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents
import CoreSpotlight
import Foundation

// Playlists, albums and artists are in Spotlight from iOS 18; a tap opens
// them through their Open intents. Songs are not indexed: a library has
// thousands that change with every download, and Play Song finds them.

@available(iOS 18.0, *)
extension PlaylistEntity: IndexedEntity {}

@available(iOS 18.0, *)
extension AlbumEntity: IndexedEntity {}

@available(iOS 18.0, *)
extension ArtistEntity: IndexedEntity {}

/// What changed for one kind of entity since it was last indexed.
@available(iOS 17.0, *)
nonisolated struct SpotlightEntityChanges<Entity: Identifiable & Equatable & Sendable>: Sendable
    where Entity.ID: Sendable
{
    /// Drop every entity of this kind first: what an earlier launch
    /// indexed may since have been deleted.
    var replacesAll = false
    var upserts: [Entity] = []
    var deletedIDs: [Entity.ID] = []

    var isEmpty: Bool {
        !replacesAll && upserts.isEmpty && deletedIDs.isEmpty
    }

    var logSummary: String {
        "replacesAll=\(replacesAll) upserts=\(upserts.count) deleted=\(deletedIDs.count)"
    }

    /// From what was indexed (nil: nothing yet in this launch) to `current`.
    init(from indexed: [Entity.ID: Entity]?, to current: [Entity]) {
        guard let indexed else {
            replacesAll = true
            upserts = current
            return
        }
        upserts = current.filter { indexed[$0.id] != $0 }
        let currentIDs = Set(current.map(\.id))
        deletedIDs = indexed.keys.filter { !currentIDs.contains($0) }
    }
}

/// One refresh's changes; nil leaves that kind as it is.
@available(iOS 17.0, *)
nonisolated struct SpotlightChanges: Sendable {
    var playlists: SpotlightEntityChanges<PlaylistEntity>?
    var albums: SpotlightEntityChanges<AlbumEntity>?
    var artists: SpotlightEntityChanges<ArtistEntity>?

    var isEmpty: Bool {
        playlists == nil && albums == nil && artists == nil
    }
}

/// Where the changes go: the Spotlight index, or a test's record.
@available(iOS 17.0, *)
nonisolated protocol SpotlightEntityStore: Sendable {
    func apply(_ changes: SpotlightChanges) async throws
}

@available(iOS 18.0, *)
nonisolated struct CoreSpotlightEntityStore: SpotlightEntityStore {
    init() {}

    func apply(_ changes: SpotlightChanges) async throws {
        if let playlists = changes.playlists {
            try await apply(playlists)
        }
        if let albums = changes.albums {
            try await apply(albums)
        }
        if let artists = changes.artists {
            try await apply(artists)
        }
    }

    /// The index is not Sendable, so each kind takes it where it is used.
    private func apply<Entity: IndexedEntity & Equatable>(
        _ changes: SpotlightEntityChanges<Entity>,
    ) async throws where Entity.ID: Sendable {
        let index = CSSearchableIndex.default()
        if changes.replacesAll {
            try await index.deleteAppEntities(ofType: Entity.self)
        }
        if !changes.deletedIDs.isEmpty {
            try await index.deleteAppEntities(identifiedBy: changes.deletedIDs, ofType: Entity.self)
        }
        if !changes.upserts.isEmpty {
            try await index.indexAppEntities(changes.upserts)
        }
    }
}

/// Keeps Spotlight's playlists, albums and artists equal to the library,
/// sending only what changed since the last refresh of this launch.
@available(iOS 17.0, *)
@MainActor
final class SpotlightEntityIndex {
    private let store: any SpotlightEntityStore
    private var playlists: [UUID: PlaylistEntity]?
    private var albums: [String: AlbumEntity]?
    private var artists: [String: ArtistEntity]?

    init(store: any SpotlightEntityStore) {
        self.store = store
    }

    /// Albums and artists wait while the browse index is building: the
    /// lists may not be whole then, and a missing row would read as
    /// deleted. The library posts a change once the index is ready.
    func refresh(using lookup: IntentLibraryLookup) async throws {
        let currentPlaylists = lookup.allPlaylists().map(PlaylistEntity.init(playlist:))
        let currentAlbums = try await lookup.allAlbums()?.map(AlbumEntity.init(album:))
        let currentArtists = try await lookup.allArtists()?.map(ArtistEntity.init(artist:))

        var changes = SpotlightChanges()
        changes.playlists = Self.nonEmpty(SpotlightEntityChanges(from: playlists, to: currentPlaylists))
        if let currentAlbums {
            changes.albums = Self.nonEmpty(SpotlightEntityChanges(from: albums, to: currentAlbums))
        }
        if let currentArtists {
            changes.artists = Self.nonEmpty(SpotlightEntityChanges(from: artists, to: currentArtists))
        }
        guard !changes.isEmpty else {
            return
        }
        AppLog.info(
            "SpotlightEntityIndex",
            "apply playlists=\(changes.playlists?.logSummary ?? "unchanged") albums=\(changes.albums?.logSummary ?? "unchanged") artists=\(changes.artists?.logSummary ?? "unchanged")",
        )
        try await store.apply(changes)
        // Remembered once Spotlight has them; a failed refresh is redone
        // from the earlier state next time.
        playlists = Self.byID(currentPlaylists)
        if let currentAlbums {
            albums = Self.byID(currentAlbums)
        }
        if let currentArtists {
            artists = Self.byID(currentArtists)
        }
    }

    private static func nonEmpty<Entity>(_ changes: SpotlightEntityChanges<Entity>) -> SpotlightEntityChanges<Entity>? {
        changes.isEmpty ? nil : changes
    }

    private static func byID<Entity: Identifiable>(_ entities: [Entity]) -> [Entity.ID: Entity] {
        Dictionary(entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}
