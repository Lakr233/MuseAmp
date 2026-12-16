//
//  LibraryResolverTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// The resolver against a real library, a real catalog cache and a real
/// `APIClient` talking to a stub server.
@MainActor
struct LibraryResolverTests {
    private let albumSongs = [(id: "so-1", title: "Shi Fen", number: 1), (id: "so-2", title: "Second", number: 2)]

    @Test
    func `offline, a search result opens with its header and asks nothing`() async throws {
        let harness = try LibraryResolverHarness()
        await harness.storeSearchStub("al-1", title: "Days Gone By")
        harness.setNetwork(.absent)

        let snapshots = await harness.snapshots(AlbumReference(albumID: "al-1"))
        let only = try #require(snapshots.first)
        #expect(snapshots.count == 1)
        #expect(only.title == "Days Gone By")
        #expect(only.artistLine == "Jay Chou")
        #expect(only.artwork == .server(coverArtID: "al-1_cover"))
        #expect(only.tracks.isEmpty)
        #expect(only.refresh == .failed(.offline))
        #expect(harness.requests.total == 0)
    }

    @Test
    func `offline, a downloaded album shows every library row`() async throws {
        let harness = try LibraryResolverHarness()
        try await harness.addToLibrary(songID: "so-1", albumID: "al-1", title: "Shi Fen", albumTitle: "Days Gone By", trackNumber: 1)
        try await harness.addToLibrary(songID: "so-2", albumID: "al-1", title: "Second", albumTitle: "Days Gone By", trackNumber: 2)
        harness.setNetwork(.absent)

        let snapshots = await harness.snapshots(AlbumReference(albumID: "al-1"))
        let only = try #require(snapshots.last)
        #expect(only.tracks.map(\.songID) == ["so-1", "so-2"])
        #expect(only.downloadedCount == 2)
        #expect(only.isPlayable)
        #expect(only.title == "Days Gone By")
        #expect(harness.requests.total == 0)
    }

    @Test
    func `the first snapshot comes before the server answers`() async throws {
        let harness = try LibraryResolverHarness()
        try await harness.addToLibrary(songID: "so-1", albumID: "al-1", title: "Shi Fen", albumTitle: "Days Gone By", trackNumber: 1)
        harness.serve(album: "al-1", title: "Days Gone By", songs: albumSongs)
        harness.setNetwork(.available)

        let snapshots = await harness.snapshots(AlbumReference(albumID: "al-1"))
        #expect(snapshots.count == 2)
        #expect(snapshots.first?.refresh == nil)
        #expect(snapshots.first?.tracks.map(\.songID) == ["so-1"])
        #expect(snapshots.last?.refresh == .updated)
        #expect(snapshots.last?.tracks.map(\.songID) == ["so-1", "so-2"])

        // The answer was recorded.
        let stored = try #require(await harness.cache.storedAlbum(id: "al-1", server: harness.key))
        #expect(stored.album.trackIDs == ["so-1", "so-2"])
    }

    @Test
    func `concurrent refreshes of one album share one request`() async throws {
        let harness = try LibraryResolverHarness()
        harness.serve(album: "al-1", title: "Days Gone By", songs: albumSongs)
        harness.setNetwork(.available)
        harness.answerDelay = 0.3

        let reference = AlbumReference(albumID: "al-1")
        async let first = harness.snapshots(reference, refresh: .always)
        async let second = harness.snapshots(reference, refresh: .always)
        let results = await [first, second]
        #expect(results.allSatisfy { $0.last?.tracks.map(\.songID) == ["so-1", "so-2"] })
        #expect(harness.requests.count("getAlbum") == 1)
    }

    @Test
    func `a stored copy younger than 15 minutes is not asked again`() async throws {
        let harness = try LibraryResolverHarness()
        await harness.storeAlbum("al-1", title: "Days Gone By", songs: albumSongs)
        harness.setNetwork(.available)

        let snapshots = await harness.snapshots(AlbumReference(albumID: "al-1"))
        #expect(snapshots.count == 1)
        #expect(snapshots.first?.refresh == .skipped)
        #expect(harness.requests.total == 0)
    }

    @Test(arguments: [StubServerBehaviour.unreachable, .failing])
    func `a failed refresh writes nothing and keeps every stored row`(behaviour: StubServerBehaviour) async throws {
        let harness = try LibraryResolverHarness()
        await harness.storeAlbum("al-1", title: "Days Gone By", songs: albumSongs, at: Date().addingTimeInterval(-3600))
        let before = await harness.cache.storedAlbum(id: "al-1", server: harness.key)
        harness.network.report(.wifi)
        harness.behaviour = behaviour

        let snapshots = await harness.snapshots(AlbumReference(albumID: "al-1"))
        #expect(snapshots.map { $0.tracks.map(\.songID) } == [["so-1", "so-2"], ["so-1", "so-2"]])
        #expect(snapshots.last?.refresh == .failed(.unreachable))
        #expect(snapshots.last?.title == "Days Gone By")
        #expect(await harness.cache.storedAlbum(id: "al-1", server: harness.key) == before)
        #expect(harness.monitor.availability == (behaviour == .unreachable ? .unreachable : .available))
    }

    @Test
    func `the unknown album is read from the library and never asked of the server`() async throws {
        let harness = try LibraryResolverHarness()
        try await harness.addToLibrary(songID: "memo-1", albumID: "unknown", title: "Memo", albumTitle: "Unknown Album")
        harness.setNetwork(.available)

        for policy in [CatalogRefreshPolicy.ifStale, .always] {
            let snapshots = await harness.snapshots(AlbumReference(albumID: "unknown"), refresh: policy)
            #expect(snapshots.count == 1)
            #expect(snapshots.first?.tracks.map(\.songID) == ["memo-1"])
            #expect(snapshots.first?.refresh == .skipped)
            #expect(snapshots.first?.displayTitle == String(localized: "Unknown Album"))
        }
        // A song of the unknown album opened from elsewhere does not ask either.
        let fromSong = await harness.snapshots(AlbumReference(albumID: nil, songID: "memo-1"), refresh: .always)
        #expect(fromSong.last?.albumID == "unknown")
        #expect(harness.requests.total == 0)
    }

    @Test
    func `a song without an album ID finds its album through the song`() async throws {
        let harness = try LibraryResolverHarness()
        harness.serve(album: "al-9", title: "Compilation", songs: [(id: "so-9", title: "Guest", number: 1)])
        harness.setNetwork(.available)

        let snapshots = await harness.snapshots(AlbumReference(albumID: nil, songID: "so-9"))
        let final = try #require(snapshots.last)
        #expect(final.albumID == "al-9")
        #expect(final.title == "Compilation")
        #expect(final.tracks.map(\.songID) == ["so-9"])
        #expect(harness.requests.count("getSong") == 1)
        #expect(harness.requests.count("getAlbum") == 1)

        // Offline later: the stored song names its album.
        harness.setNetwork(.absent)
        let offline = await harness.snapshots(AlbumReference(albumID: nil, songID: "so-9"))
        #expect(offline.last?.albumID == "al-9")
        #expect(offline.last?.tracks.map(\.songID) == ["so-9"])
    }

    @Test
    func `a song the library has opens the library's album without asking for the song`() async throws {
        let harness = try LibraryResolverHarness()
        try await harness.addToLibrary(songID: "so-1", albumID: "al-1", title: "Shi Fen", albumTitle: "Days Gone By", trackNumber: 1)
        harness.serve(album: "al-1", title: "Days Gone By", songs: albumSongs)
        harness.setNetwork(.available)

        let snapshots = await harness.snapshots(AlbumReference(albumID: nil, songID: "so-1"))
        #expect(snapshots.first?.albumID == "al-1")
        #expect(snapshots.first?.tracks.map(\.songID) == ["so-1"])
        #expect(harness.requests.count("getSong") == 0)
    }

    @Test
    func `not found keeps the downloaded rows`() async throws {
        let harness = try LibraryResolverHarness()
        try await harness.addToLibrary(songID: "so-1", albumID: "al-1", title: "Shi Fen", albumTitle: "Days Gone By", trackNumber: 1)
        harness.setNetwork(.available)

        let snapshots = await harness.snapshots(AlbumReference(albumID: "al-1"))
        let final = try #require(snapshots.last)
        #expect(final.refresh == .notFound)
        #expect(final.serverState == .notFound)
        #expect(final.tracks.map(\.songID) == ["so-1"])
    }

    @Test
    func `signing out forgets this session's answers`() async throws {
        let harness = try LibraryResolverHarness()
        harness.serve(album: "al-1", title: "Days Gone By", songs: albumSongs)
        harness.setNetwork(.available)
        _ = await harness.snapshots(AlbumReference(albumID: "al-1"))
        #expect(await harness.resolver.storedAlbum(for: AlbumReference(albumID: "al-1")).tracks.count == 2)

        await harness.resolver.forget(server: harness.key)
        await harness.cache.removeAll(server: harness.key)
        let after = await harness.resolver.storedAlbum(for: AlbumReference(albumID: "al-1"))
        #expect(after.tracks.isEmpty)
    }

    @Test
    func `playlist refresh asks each song once and records the answers`() async throws {
        let harness = try LibraryResolverHarness()
        harness.serve(album: "al-1", title: "Days Gone By", songs: albumSongs)
        harness.setNetwork(.available)

        let songs = await harness.resolver.refreshSongs(ids: ["so-1", "so-2", "so-1", "", "missing"])
        #expect(Set(songs.keys) == ["so-1", "so-2"])
        #expect(harness.requests.count("getSong") == 3)
        #expect(await harness.cache.song(id: "so-1", server: harness.key)?.record.title == "Shi Fen")
    }
}
