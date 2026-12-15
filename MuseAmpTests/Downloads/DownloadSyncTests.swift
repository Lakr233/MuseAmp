import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import os
import Testing

@Suite(.serialized)
struct DownloadSyncTests {
    // MARK: - PlaylistEntry metadata persistence

    @Test
    func `PlaylistEntry full metadata round-trips through database`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let playlist = try await database.createPlaylist(name: "Test")

        let entry = PlaylistEntry(
            trackID: "track-1",
            title: "Song 1",
            artistName: "Artist",
            albumID: "album-42",
            albumTitle: "My Album",
            artworkURL: "https://example.com/art.jpg",
            durationMillis: 240_000,
            trackNumber: 3,
            lyrics: "Hello world",
        )
        try await database.addEntry(entry, to: playlist.id)

        let playlistRecord = try database.fetchPlaylist(id: playlist.id)
        let fetched = try #require(playlistRecord)
        let fetchedEntry = try #require(fetched.entries.first)
        #expect(fetchedEntry.albumID == "album-42")
        #expect(fetchedEntry.albumTitle == "My Album")
        #expect(fetchedEntry.durationMillis == 240_000)
        #expect(fetchedEntry.trackNumber == 3)
        #expect(fetchedEntry.lyrics == "Hello world")
    }

    @Test
    func `PlaylistEntry nil optional fields round-trip correctly`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let playlist = try await database.createPlaylist(name: "Test")

        let entry = PlaylistEntry(
            trackID: "track-2",
            title: "Song 2",
            artistName: "Artist",
            artworkURL: nil,
        )
        try await database.addEntry(entry, to: playlist.id)

        let playlistRecord = try database.fetchPlaylist(id: playlist.id)
        let fetched = try #require(playlistRecord)
        let fetchedEntry = try #require(fetched.entries.first)
        #expect(fetchedEntry.albumID == nil)
        #expect(fetchedEntry.albumTitle == nil)
        #expect(fetchedEntry.durationMillis == nil)
        #expect(fetchedEntry.trackNumber == nil)
        #expect(fetchedEntry.lyrics == nil)
    }

    // MARK: - updateSongLyrics

    @Test
    func `updateSongLyrics updates lyrics for matching track`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let playlist = try await database.createPlaylist(name: "Lyrics Test")

        let entry = PlaylistEntry(trackID: "t1", title: "Song", artistName: "A", artworkURL: nil)
        try await database.addEntry(entry, to: playlist.id)

        try await database.updateSongLyrics("New lyrics here", trackID: "t1", playlistID: playlist.id)

        let playlistRecord = try database.fetchPlaylist(id: playlist.id)
        let fetched = try #require(playlistRecord)
        #expect(fetched.entries.first?.lyrics == "New lyrics here")
    }

    @Test
    func `updateSongLyrics does nothing for non-matching track`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let playlist = try await database.createPlaylist(name: "Lyrics Test")

        let entry = PlaylistEntry(trackID: "t1", title: "Song", artistName: "A", artworkURL: nil)
        try await database.addEntry(entry, to: playlist.id)

        try await database.updateSongLyrics("Lyrics", trackID: "nonexistent", playlistID: playlist.id)

        let playlistRecord = try database.fetchPlaylist(id: playlist.id)
        let fetched = try #require(playlistRecord)
        #expect(fetched.entries.first?.lyrics == nil)
    }

    // MARK: - PlaylistStore.addSong notifications

    @Test
    func `PlaylistStore.addSong posts change notification for new songs`() throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let store = PlaylistStore(database: database)
        let playlist = store.createPlaylist(name: "Callback Test")

        let notificationCount = OSAllocatedUnfairLock(initialState: 0)
        let observer = NotificationCenter.default.addObserver(
            forName: .playlistsDidChange,
            object: store,
            queue: nil,
        ) { _ in
            notificationCount.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let entry = PlaylistEntry(trackID: "s1", title: "Song", artistName: "A", artworkURL: nil)
        let inserted = store.addSong(entry, to: playlist.id)

        #expect(inserted == true)
        #expect(notificationCount.withLock { $0 } == 1)
        #expect(store.playlist(for: playlist.id)?.songs.first?.trackID == "s1")
    }

    @Test
    func `PlaylistStore.addSong inserts duplicate playlist entries with fresh IDs`() throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let store = PlaylistStore(database: database)
        let playlist = store.createPlaylist(name: "Dup Test")

        let entry = PlaylistEntry(trackID: "s1", title: "Song", artistName: "A", artworkURL: nil)
        store.addSong(entry, to: playlist.id)

        let inserted = store.addSong(entry, to: playlist.id)

        #expect(inserted == true)
        let songs = try #require(store.playlist(for: playlist.id)?.songs)
        #expect(songs.count == 2)
        #expect(Set(songs.map(\.entryID)).count == 2)
    }
}
