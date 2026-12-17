//
//  PlaylistStoreInsertTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// Drops on the playlist page: songs from elsewhere go in at the gap they
/// were dropped in, and the page's own rows move there (plan §7.2).
@MainActor
struct PlaylistStoreInsertTests {
    private static func entry(_ id: String) -> PlaylistEntry {
        PlaylistEntry(trackID: id, title: id.uppercased(), artistName: "Adele", albumTitle: "25")
    }

    private func makeStore() throws -> (PlaylistStore, TestLibrarySandbox) {
        let sandbox = TestLibrarySandbox()
        return try (PlaylistStore(database: sandbox.makeDatabase()), sandbox)
    }

    @Test
    func `songs go in at the gap, under new entry IDs, in their order`() throws {
        let (store, sandbox) = try makeStore()
        defer { withExtendedLifetime(sandbox) {} }
        let mix = store.createPlaylist(name: "Mix", songs: ["a", "b", "c"].map(Self.entry))
        let before = try #require(store.playlist(for: mix.id)).songs

        let changed = store.insertSongs([Self.entry("x"), Self.entry("y")], into: mix.id, at: 1)

        #expect(changed)
        let songs = try #require(store.playlist(for: mix.id)).songs
        #expect(songs.map(\.trackID) == ["a", "x", "y", "b", "c"])
        // The rows that were there keep their IDs; the new ones get theirs.
        #expect(songs.filter { ["a", "b", "c"].contains($0.trackID) }.map(\.entryID) == before.map(\.entryID))
        #expect(Set(songs.map(\.entryID)).count == 5)
    }

    @Test
    func `a song the playlist holds goes in again, as a row of its own`() throws {
        let (store, sandbox) = try makeStore()
        defer { withExtendedLifetime(sandbox) {} }
        let mix = store.createPlaylist(name: "Mix", songs: ["a", "b"].map(Self.entry))
        let a = try #require(store.playlist(for: mix.id)?.songs.first)

        store.insertSongs([a, a], into: mix.id, at: 2)

        let songs = try #require(store.playlist(for: mix.id)).songs
        #expect(songs.map(\.trackID) == ["a", "b", "a", "a"])
        #expect(Set(songs.map(\.entryID)).count == 4)
    }

    @Test
    func `a gap out of range is clamped to the first or the last`() throws {
        let (store, sandbox) = try makeStore()
        defer { withExtendedLifetime(sandbox) {} }
        let mix = store.createPlaylist(name: "Mix", songs: ["a", "b"].map(Self.entry))

        store.insertSongs([Self.entry("first")], into: mix.id, at: -3)
        store.insertSongs([Self.entry("last")], into: mix.id, at: 99)

        #expect(store.playlist(for: mix.id)?.songs.map(\.trackID) == ["first", "a", "b", "last"])
    }

    @Test
    func `nothing to insert, or no playlist, changes nothing`() throws {
        let (store, sandbox) = try makeStore()
        defer { withExtendedLifetime(sandbox) {} }
        let mix = store.createPlaylist(name: "Mix", songs: ["a"].map(Self.entry))

        #expect(!store.insertSongs([], into: mix.id, at: 0))
        #expect(!store.insertSongs([Self.entry("x")], into: UUID(), at: 0))
        #expect(store.playlist(for: mix.id)?.songs.map(\.trackID) == ["a"])
    }

    @Test
    func `Liked Songs takes an insert like any playlist`() throws {
        let (store, sandbox) = try makeStore()
        defer { withExtendedLifetime(sandbox) {} }
        store.toggleLiked(Self.entry("a"))
        store.toggleLiked(Self.entry("b"))
        let likedID = Playlist.likedSongsPlaylistID
        let liked = try #require(store.playlist(for: likedID)).songs.map(\.trackID)

        store.insertSongs([Self.entry("x")], into: likedID, at: 1)

        var expected = liked
        expected.insert("x", at: 1)
        #expect(store.playlist(for: likedID)?.songs.map(\.trackID) == expected)
        #expect(store.isLiked(trackID: "x"))
    }

    @Test
    func `rows dragged within the page move to the gap, in drag order`() throws {
        let (store, sandbox) = try makeStore()
        defer { withExtendedLifetime(sandbox) {} }
        let mix = store.createPlaylist(name: "Mix", songs: ["a", "b", "c", "d"].map(Self.entry))
        let ids = try #require(store.playlist(for: mix.id)).songs.map(\.entryID)

        // d and a, dropped in the gap before c.
        store.moveSongs(entryIDs: [ids[3], ids[0]], in: mix.id, toInsertionIndex: 2)
        #expect(store.playlist(for: mix.id)?.songs.map(\.trackID) == ["b", "d", "a", "c"])

        // One row moves by its ID, to the end.
        let moved = try #require(store.playlist(for: mix.id)).songs.map(\.entryID)
        store.moveSongs(entryIDs: [moved[0]], in: mix.id, toInsertionIndex: 4)
        #expect(store.playlist(for: mix.id)?.songs.map(\.trackID) == ["d", "a", "c", "b"])
        #expect(Set(store.playlist(for: mix.id)?.songs.map(\.entryID) ?? []) == Set(ids))
    }

    @Test
    func `the order after a move is the list without the rows, with them back at the gap`() {
        let list = ["a", "b", "c", "d", "e"]
        #expect(PlaylistStore.order(list, moving: ["b"], toInsertionIndex: 4) == ["a", "c", "d", "b", "e"])
        #expect(PlaylistStore.order(list, moving: ["d"], toInsertionIndex: 1) == ["a", "d", "b", "c", "e"])
        #expect(PlaylistStore.order(list, moving: ["e", "a"], toInsertionIndex: 2) == ["b", "e", "a", "c", "d"])
        #expect(PlaylistStore.order(list, moving: ["a"], toInsertionIndex: 99) == ["b", "c", "d", "e", "a"])
        #expect(PlaylistStore.order(list, moving: ["z"], toInsertionIndex: 0) == list)
        // A row named twice moves once.
        #expect(PlaylistStore.order(list, moving: ["b", "b"], toInsertionIndex: 4) == ["a", "c", "d", "b", "e"])
        #expect(PlaylistStore.order(list, moving: ["e", "a", "e"], toInsertionIndex: 2) == ["b", "e", "a", "c", "d"])
    }

    @Test
    func `a row named twice in a move is not doubled`() throws {
        let (store, sandbox) = try makeStore()
        defer { withExtendedLifetime(sandbox) {} }
        let mix = store.createPlaylist(name: "Mix", songs: ["a", "b", "c"].map(Self.entry))
        let ids = try #require(store.playlist(for: mix.id)).songs.map(\.entryID)

        store.moveSongs(entryIDs: [ids[0], ids[2], ids[0]], in: mix.id, toInsertionIndex: 2)

        #expect(store.playlist(for: mix.id)?.songs.map(\.trackID) == ["b", "a", "c"])
        #expect(store.playlist(for: mix.id)?.songs.map(\.entryID).count == 3)
    }
}
