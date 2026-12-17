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
nonisolated struct SpotlightEntityChanges<Entity: SpotlightIndexable>: Sendable {
    /// Drop every entity of this kind first: nothing says what an earlier
    /// launch indexed, and some of it may since have been deleted.
    var replacesAll = false
    var upserts: [Entity] = []
    var deletedIDs: [Entity.ID] = []
    /// What Spotlight has of this kind once the changes are applied.
    var fingerprints: [String: String] = [:]

    var isEmpty: Bool {
        !replacesAll && upserts.isEmpty && deletedIDs.isEmpty
    }

    var logSummary: String {
        "replacesAll=\(replacesAll) upserts=\(upserts.count) deleted=\(deletedIDs.count)"
    }

    /// From what was indexed (fingerprints by ID; nil when unknown) to
    /// `current`.
    init(from indexed: [String: String]?, to current: [Entity]) {
        var currentFingerprints: [String: String] = [:]
        currentFingerprints.reserveCapacity(current.count)
        var unique: [Entity] = []
        unique.reserveCapacity(current.count)
        for entity in current where currentFingerprints[entity.spotlightKey] == nil {
            currentFingerprints[entity.spotlightKey] = entity.spotlightFingerprint
            unique.append(entity)
        }
        fingerprints = currentFingerprints
        guard let indexed else {
            replacesAll = true
            upserts = unique
            return
        }
        upserts = unique.filter { indexed[$0.spotlightKey] != currentFingerprints[$0.spotlightKey] }
        deletedIDs = indexed.keys
            .filter { currentFingerprints[$0] == nil }
            .sorted()
            .compactMap(Entity.spotlightID(fromKey:))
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
    private func apply<Entity: IndexedEntity & SpotlightIndexable>(
        _ changes: SpotlightEntityChanges<Entity>,
    ) async throws {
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
/// sending only what changed since Spotlight was last given them, in this
/// launch or an earlier one (`SpotlightIndexedState`).
@available(iOS 17.0, *)
@MainActor
final class SpotlightEntityIndex {
    private let store: any SpotlightEntityStore
    private let stateStore: any SpotlightIndexedStateStore
    private let language: String
    /// What Spotlight has; read from `stateStore` on the first refresh.
    private var indexed: SpotlightIndexedState?

    init(
        store: any SpotlightEntityStore,
        stateStore: any SpotlightIndexedStateStore,
        language: String = SpotlightEntityIndex.appLanguage,
    ) {
        self.store = store
        self.stateStore = stateStore
        self.language = language
    }

    /// The language the app runs in, which the subtitles are written in.
    nonisolated static var appLanguage: String {
        Bundle.main.preferredLocalizations.first ?? "en"
    }

    /// Albums and artists wait while the browse index is building: the
    /// lists may not be whole then, and a missing row would read as
    /// deleted. The library posts a change once the index is ready.
    func refresh(using lookup: IntentLibraryLookup) async throws {
        let before = await indexedState()
        let currentPlaylists = lookup.allPlaylists().map(PlaylistEntity.init(playlist:))
        let currentAlbums = try await lookup.allAlbums()?.map(AlbumEntity.init(album:))
        let currentArtists = try await lookup.allArtists()?.map(ArtistEntity.init(artist:))

        var after = before
        var changes = SpotlightChanges()
        let playlistChanges = SpotlightEntityChanges(from: before.playlists, to: currentPlaylists)
        changes.playlists = Self.nonEmpty(playlistChanges)
        after.playlists = playlistChanges.fingerprints
        if let currentAlbums {
            let albumChanges = SpotlightEntityChanges(from: before.albums, to: currentAlbums)
            changes.albums = Self.nonEmpty(albumChanges)
            after.albums = albumChanges.fingerprints
        }
        if let currentArtists {
            let artistChanges = SpotlightEntityChanges(from: before.artists, to: currentArtists)
            changes.artists = Self.nonEmpty(artistChanges)
            after.artists = artistChanges.fingerprints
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
        indexed = after
        do {
            try await stateStore.save(after)
        } catch {
            // The next launch sends again what changed since the last save.
            AppLog.error("SpotlightEntityIndex", "save indexed state failed error=\(error.localizedDescription)")
        }
    }

    /// The saved state, or an empty one (everything replaced) when none is
    /// saved, it cannot be read, or it was written by another version or in
    /// another language.
    private func indexedState() async -> SpotlightIndexedState {
        if let indexed {
            return indexed
        }
        if let saved = await stateStore.load(),
           saved.version == SpotlightIndexedState.currentVersion,
           saved.language == language
        {
            indexed = saved
            return saved
        }
        AppLog.info("SpotlightEntityIndex", "no usable indexed state, replacing all language=\(language)")
        let empty = SpotlightIndexedState(language: language)
        indexed = empty
        return empty
    }

    private static func nonEmpty<Entity>(_ changes: SpotlightEntityChanges<Entity>) -> SpotlightEntityChanges<Entity>? {
        changes.isEmpty ? nil : changes
    }
}
