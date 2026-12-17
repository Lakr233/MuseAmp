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

/// What Spotlight is sent: everything once per launch, then only changes,
/// with deleted playlists, albums and artists removed.
@MainActor
struct SpotlightEntityIndexTests {
    private static let library = [
        intentTrack("a1", artist: "Alpha", album: "First Light", albumID: "album-a"),
        intentTrack("b1", artist: "Beta", album: "Coast", albumID: "album-b"),
    ]

    @Test
    @available(iOS 17.0, *)
    func `the first refresh replaces what an earlier launch indexed`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Road", trackIDs: ["a1"])
        let store = RecordingSpotlightStore()
        let index = SpotlightEntityIndex(store: store)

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
        let index = SpotlightEntityIndex(store: store)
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
        let index = SpotlightEntityIndex(store: store)

        try await index.refresh(using: fixture.lookup)
        try await index.refresh(using: fixture.lookup)

        #expect(await store.applied.count == 1)
    }

    @Test
    @available(iOS 17.0, *)
    func `a refresh Spotlight refused is sent again`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let store = RecordingSpotlightStore()
        let index = SpotlightEntityIndex(store: store)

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
