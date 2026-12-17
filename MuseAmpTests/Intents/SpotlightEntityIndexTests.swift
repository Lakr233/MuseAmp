//
//  SpotlightEntityIndexTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// What Spotlight is sent: everything once, then only changes, in this
/// launch and the next ones, with deleted playlists, albums and artists
/// removed.
@MainActor
struct SpotlightEntityIndexTests {
    private static let library = [
        intentTrack("a1", artist: "Alpha", album: "First Light", albumID: "album-a"),
        intentTrack("b1", artist: "Beta", album: "Coast", albumID: "album-b"),
    ]

    @Test
    @available(iOS 17.0, *)
    func `the first refresh without a saved state replaces everything`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Road", trackIDs: ["a1"])
        let store = RecordingSpotlightStore()
        let index = SpotlightEntityIndex(store: store, stateStore: MemorySpotlightState())

        try await index.refresh(using: fixture.lookup)

        let applied = await store.applied
        #expect(applied.count == 1)
        let first = try #require(applied.first)
        let playlists = try #require(first.playlists)
        #expect(playlists.replacesAll)
        #expect(playlists.upserts.contains(PlaylistEntity(playlist: playlist)))
        let albums = try #require(first.albums)
        #expect(albums.replacesAll)
        #expect(Set(albums.upserts.map(\.id)) == ["album-a", "album-b"])
        let artists = try #require(first.artists)
        #expect(artists.replacesAll)
        #expect(Set(artists.upserts.map(\.name)) == ["Alpha", "Beta"])
    }

    @Test
    @available(iOS 17.0, *)
    func `later refreshes send only what changed, and remove what is gone`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let kept = try fixture.makePlaylist("Road", trackIDs: ["a1"])
        let gone = try fixture.makePlaylist("Old", trackIDs: ["b1"])
        let store = RecordingSpotlightStore()
        let index = SpotlightEntityIndex(store: store, stateStore: MemorySpotlightState())
        try await index.refresh(using: fixture.lookup)

        fixture.playlistStore.renamePlaylist(id: kept.id, name: "Road Trip")
        fixture.playlistStore.deletePlaylist(id: gone.id)
        fixture.database.removeTrack(trackID: "b1")
        try await index.refresh(using: fixture.lookup)

        let applied = await store.applied
        #expect(applied.count == 2)
        let second = try #require(applied.last)
        let playlists = try #require(second.playlists)
        #expect(!playlists.replacesAll)
        #expect(playlists.upserts.map(\.name) == ["Road Trip"])
        #expect(playlists.deletedIDs == [gone.id])
        let albums = try #require(second.albums)
        #expect(albums.upserts.isEmpty)
        #expect(albums.deletedIDs == ["album-b"])
        let artists = try #require(second.artists)
        #expect(artists.deletedIDs == [ArtistIdentity.key(for: "Beta")])
    }

    @Test
    @available(iOS 17.0, *)
    func `a refresh with nothing changed sends nothing`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        _ = try fixture.makePlaylist("Road", trackIDs: ["a1"])
        let store = RecordingSpotlightStore()
        let index = SpotlightEntityIndex(store: store, stateStore: MemorySpotlightState())

        try await index.refresh(using: fixture.lookup)
        try await index.refresh(using: fixture.lookup)

        #expect(await store.applied.count == 1)
    }

    @Test
    @available(iOS 17.0, *)
    func `a refresh Spotlight refused is sent again`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let store = RecordingSpotlightStore()
        let index = SpotlightEntityIndex(store: store, stateStore: MemorySpotlightState())

        await store.failNext()
        await #expect(throws: RecordingSpotlightStore.Refused.self) {
            try await index.refresh(using: fixture.lookup)
        }
        try await index.refresh(using: fixture.lookup)

        let applied = await store.applied
        #expect(applied.count == 1)
        #expect(applied.first?.albums?.replacesAll == true)
    }
}

// MARK: - Between launches (review M1)

@MainActor
struct SpotlightIndexedStateTests {
    private static let library = [
        intentTrack("a1", artist: "Alpha", album: "First Light", albumID: "album-a"),
        intentTrack("b1", artist: "Beta", album: "Coast", albumID: "album-b"),
    ]

    @Test
    @available(iOS 17.0, *)
    func `a launch with an unchanged library sends Spotlight nothing`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        _ = try fixture.makePlaylist("Road", trackIDs: ["a1"])
        let saved = MemorySpotlightState()
        let store = RecordingSpotlightStore()
        try await SpotlightEntityIndex(store: store, stateStore: saved).refresh(using: fixture.lookup)
        #expect(await store.applied.count == 1)

        // The next launch: a new index over the same saved state.
        try await SpotlightEntityIndex(store: store, stateStore: saved).refresh(using: fixture.lookup)

        #expect(await store.applied.count == 1)
    }

    @Test
    @available(iOS 17.0, *)
    func `a launch sends only what changed while the app was closed`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let road = try fixture.makePlaylist("Road", trackIDs: ["a1"])
        let saved = MemorySpotlightState()
        try await SpotlightEntityIndex(store: RecordingSpotlightStore(), stateStore: saved).refresh(using: fixture.lookup)

        fixture.playlistStore.renamePlaylist(id: road.id, name: "Road Trip")
        fixture.database.removeTrack(trackID: "b1")
        let store = RecordingSpotlightStore()
        try await SpotlightEntityIndex(store: store, stateStore: saved).refresh(using: fixture.lookup)

        let applied = await store.applied
        #expect(applied.count == 1)
        let changes = try #require(applied.first)
        let playlists = try #require(changes.playlists)
        #expect(!playlists.replacesAll)
        #expect(playlists.upserts.map(\.id) == [road.id])
        #expect(playlists.deletedIDs.isEmpty)
        let albums = try #require(changes.albums)
        #expect(!albums.replacesAll)
        #expect(albums.upserts.isEmpty)
        #expect(albums.deletedIDs == ["album-b"])
        let artists = try #require(changes.artists)
        #expect(!artists.replacesAll)
        #expect(artists.upserts.isEmpty)
        #expect(artists.deletedIDs == [ArtistIdentity.key(for: "Beta")])
    }

    @Test
    @available(iOS 17.0, *)
    func `an unreadable saved file replaces everything once`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let url = fixture.sandbox.baseDirectory.appendingPathComponent("spotlight-indexed-entities.json")
        try Data("not json".utf8).write(to: url)
        let file = SpotlightIndexedStateFile(url: url)
        #expect(await file.load() == nil)

        let store = RecordingSpotlightStore()
        try await SpotlightEntityIndex(store: store, stateStore: file).refresh(using: fixture.lookup)
        let first = try #require(await store.applied.first)
        #expect(first.playlists?.replacesAll == true)
        #expect(first.albums?.replacesAll == true)
        #expect(first.artists?.replacesAll == true)

        // Saved now: the next launch reads it and sends nothing.
        #expect(await file.load()?.albums?.keys.sorted() == ["album-a", "album-b"])
        try await SpotlightEntityIndex(store: store, stateStore: file).refresh(using: fixture.lookup)
        #expect(await store.applied.count == 1)
    }

    @Test
    @available(iOS 17.0, *)
    func `another app language or state version replaces everything`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let saved = MemorySpotlightState()
        try await SpotlightEntityIndex(store: RecordingSpotlightStore(), stateStore: saved, language: "en")
            .refresh(using: fixture.lookup)

        let store = RecordingSpotlightStore()
        // Subtitles were indexed in English.
        try await SpotlightEntityIndex(store: store, stateStore: saved, language: "zh-Hans").refresh(using: fixture.lookup)
        #expect(await store.applied.first?.albums?.replacesAll == true)

        var old = try #require(await saved.load())
        old.version = SpotlightIndexedState.currentVersion - 1
        await saved.save(old)
        try await SpotlightEntityIndex(store: store, stateStore: saved, language: "zh-Hans").refresh(using: fixture.lookup)
        #expect(await store.applied.count == 2)
        #expect(await store.applied.last?.playlists?.replacesAll == true)
    }

    @Test
    @available(iOS 17.0, *)
    func `fingerprints change with what Spotlight shows and nothing else`() {
        let id = UUID()
        let road = PlaylistEntity(id: id, name: "Road", songCount: 2)
        #expect(road.spotlightFingerprint == PlaylistEntity(id: id, name: "Road", songCount: 2).spotlightFingerprint)
        #expect(road.spotlightFingerprint != PlaylistEntity(id: id, name: "Road", songCount: 3).spotlightFingerprint)
        #expect(road.spotlightFingerprint != PlaylistEntity(id: id, name: "Road Trip", songCount: 2).spotlightFingerprint)
        #expect(SpotlightFingerprint.of(["ab", "c"]) != SpotlightFingerprint.of(["a", "bc"]))
        #expect(PlaylistEntity.spotlightID(fromKey: road.spotlightKey) == id)
    }
}

/// A saved state shared by the "launches" of one test.
actor MemorySpotlightState: SpotlightIndexedStateStore {
    private var state: SpotlightIndexedState?

    func load() -> SpotlightIndexedState? {
        state
    }

    func save(_ state: SpotlightIndexedState) {
        self.state = state
    }
}

/// Records what would reach Spotlight.
@available(iOS 17.0, *)
actor RecordingSpotlightStore: SpotlightEntityStore {
    struct Refused: Error {}

    private(set) var applied: [SpotlightChanges] = []
    private var refusesNext = false

    func failNext() {
        refusesNext = true
    }

    func apply(_ changes: SpotlightChanges) throws {
        if refusesNext {
            refusesNext = false
            throw Refused()
        }
        applied.append(changes)
    }
}
