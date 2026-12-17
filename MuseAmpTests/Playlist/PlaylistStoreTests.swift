import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import os
import Testing

@Suite(.serialized)
@MainActor
struct PlaylistStoreTests {
    private func makeTempStore() throws -> (TestLibrarySandbox, PlaylistStore) {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let store = PlaylistStore(database: database)
        return (sandbox, store)
    }

    private func userPlaylists(in store: PlaylistStore) -> [Playlist] {
        store.playlists.filter { $0.id != Playlist.likedSongsPlaylistID }
    }

    @Test
    func `Create playlist adds to store`() throws {
        let (_, store) = try makeTempStore()
        let playlist = store.createPlaylist(name: "My Playlist")

        #expect(userPlaylists(in: store).count == 1)
        #expect(playlist.name == "My Playlist")
        #expect(playlist.songs.isEmpty)
    }

    @Test
    func `A new playlist with songs is written and announced once, each song a new row`() throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let store = PlaylistStore(database: database)
        let entry = PlaylistEntry(trackID: "t1", title: "Hello", artistName: "Adele", albumID: "al1")
        let notifications = OSAllocatedUnfairLock(initialState: 0)
        let observer = NotificationCenter.default.addObserver(
            forName: .playlistsDidChange,
            object: store,
            queue: nil,
        ) { _ in
            notifications.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let playlist = store.createPlaylist(name: "Mix", songs: [entry, entry])

        // B15: never an empty playlist first and its songs after.
        #expect(notifications.withLock { $0 } == 1)
        #expect(playlist.name == "Mix")
        #expect(playlist.songs.map(\.trackID) == ["t1", "t1"])
        #expect(Set(playlist.songs.map(\.entryID)).count == 2)
        #expect(!playlist.songs.contains { $0.entryID == entry.entryID })
        let reread = PlaylistStore(database: database).playlist(for: playlist.id)
        #expect(reread?.songs.map(\.entryID) == playlist.songs.map(\.entryID))
        #expect(reread?.songs.allSatisfy { $0.albumID == "al1" } == true)
    }

    /// review-p3 H2: liking a list is one write and one notification; songs
    /// liked already and repeats are left out.
    @Test
    func `Liking a list writes once and skips songs liked already`() throws {
        let (sandbox, store) = try makeTempStore()
        let entries = (1 ... 50).map { PlaylistEntry(trackID: "t\($0)", title: "Song \($0)", artistName: "Adele") }
        #expect(store.toggleLiked(entries[3]) == .liked)
        let notifications = OSAllocatedUnfairLock(initialState: 0)
        let observer = NotificationCenter.default.addObserver(
            forName: .playlistsDidChange,
            object: store,
            queue: nil,
        ) { _ in
            notifications.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let liked = try #require(store.like(entries + [entries[9]]))

        #expect(notifications.withLock { $0 } == 1)
        #expect(liked.count == 49)
        #expect(!liked.contains { $0.trackID == "t4" })
        #expect(store.likedSongsPlaylist()?.songs.count == 50)
        #expect(store.like(Array(entries.prefix(5))) == [])
        #expect(store.like([]) == [])
        #expect(notifications.withLock { $0 } == 1)
        withExtendedLifetime(sandbox) {}
    }

    @Test
    func `Delete playlist removes from store`() throws {
        let (_, store) = try makeTempStore()
        let playlist = store.createPlaylist(name: "To Delete")
        store.deletePlaylist(id: playlist.id)

        #expect(userPlaylists(in: store).isEmpty)
    }

    @Test
    func `Delete playlists removes selected playlists from store`() throws {
        let (_, store) = try makeTempStore()
        let first = store.createPlaylist(name: "First")
        _ = store.createPlaylist(name: "Second")
        let third = store.createPlaylist(name: "Third")

        store.deletePlaylists(ids: [first.id, third.id])

        #expect(userPlaylists(in: store).count == 1)
        #expect(userPlaylists(in: store).first?.name == "Second")
    }

    @Test
    func `Batch edits post one notification and their change batch posts none`() async throws {
        let (_, store) = try makeTempStore()
        let target = store.createPlaylist(name: "Target")
        let source = store.importPlaylist(
            name: "Source",
            entries: (0 ..< 25).map { PlaylistEntry(trackID: "t\($0)", title: "T\($0)", artistName: "A") },
        )
        // Let the setup writes' change batches go out first.
        try await Task.sleep(for: .milliseconds(500))

        let notifications = OSAllocatedUnfairLock(initialState: [Set<UUID>?]())
        let observer = NotificationCenter.default.addObserver(
            forName: .playlistsDidChange,
            object: store,
            queue: nil,
        ) { notification in
            let ids = (notification.userInfo?[AppNotificationUserInfoKey.playlistIDs] as? [UUID]).map(Set.init)
            notifications.withLock { $0.append(ids) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        store.mergeSongs(from: source.id, into: target.id)

        #expect(store.playlist(for: target.id)?.songs.map(\.trackID) == source.songs.map(\.trackID))
        #expect(notifications.withLock { $0 } == [[target.id]])
        // The coalesced change for this write re-reads the playlist and finds
        // nothing new.
        try await Task.sleep(for: .milliseconds(600))
        #expect(notifications.withLock { $0 }.count == 1)

        // A write made outside the store arrives through the change batch.
        _ = try store.databaseManager.sendSynchronously(
            .addPlaylistEntries([PlaylistEntry(trackID: "outside", title: "O", artistName: "A")], playlistID: target.id),
        )
        for _ in 0 ..< 100 where notifications.withLock({ $0.count }) < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(notifications.withLock { $0 } == [[target.id], [target.id]])
        #expect(store.playlist(for: target.id)?.songs.last?.trackID == "outside")
    }

    @Test
    func `Refreshed catalog data never blanks stored fields`() {
        let existing = PlaylistEntry(
            entryID: "entry-1",
            trackID: "t1",
            title: "Stored",
            artistName: "Stored Artist",
            albumID: "album-1",
            albumTitle: "Stored Album",
            artworkURL: "stored-art",
            durationMillis: 1000,
            trackNumber: 1,
        )
        let partial = PlaylistEntry(trackID: "t1", title: "", artistName: " ", albumTitle: "", artworkURL: nil)
        #expect(PlaylistStore.mergeRefreshedEntry(existing: existing, refreshed: partial) == existing)

        let full = PlaylistEntry(
            trackID: "t1",
            title: "New",
            artistName: "New Artist",
            albumID: "album-2",
            albumTitle: "New Album",
            artworkURL: "new-art",
            durationMillis: 2000,
            trackNumber: 2,
        )
        let merged = PlaylistStore.mergeRefreshedEntry(existing: existing, refreshed: full)
        #expect(merged.entryID == "entry-1")
        #expect(merged.title == "New")
        #expect(merged.artistName == "New Artist")
        #expect(merged.albumID == "album-2")
        #expect(merged.albumTitle == "New Album")
        #expect(merged.artworkURL == "new-art")
        #expect(merged.durationMillis == 2000)
        #expect(merged.trackNumber == 2)
    }

    @Test
    func `Remove and move by entry ID touch only that entry`() throws {
        let (_, store) = try makeTempStore()
        let playlist = store.importPlaylist(
            name: "IDs",
            entries: ["a", "b", "a", "c"].map { PlaylistEntry(trackID: $0, title: $0, artistName: "A") },
        )
        let secondA = playlist.songs[2]

        store.moveSong(entryID: secondA.entryID, in: playlist.id, to: 0)
        #expect(store.playlist(for: playlist.id)?.songs.map(\.entryID).first == secondA.entryID)

        store.removeSong(entryID: secondA.entryID, from: playlist.id)
        #expect(store.playlist(for: playlist.id)?.songs.map(\.trackID) == ["a", "b", "c"])
        #expect(store.playlist(for: playlist.id)?.songs.first?.entryID == playlist.songs[0].entryID)

        #expect(store.removeDuplicateSongs(in: playlist.id) == 0)
    }

    @Test
    func `Rename playlist updates name`() throws {
        let (_, store) = try makeTempStore()
        let playlist = store.createPlaylist(name: "Old Name")
        store.renamePlaylist(id: playlist.id, name: "New Name")

        #expect(store.playlist(for: playlist.id)?.name == "New Name")
    }

    @Test
    func `Add song to playlist`() throws {
        let (_, store) = try makeTempStore()
        let playlist = store.createPlaylist(name: "Songs")
        let song = PlaylistEntry(trackID: "123", title: "Test Song", artistName: "Artist", artworkURL: nil)

        store.addSong(song, to: playlist.id)

        #expect(store.playlist(for: playlist.id)?.songs.count == 1)
        #expect(store.playlist(for: playlist.id)?.songs.first?.title == "Test Song")
    }

    @Test
    func `Adding duplicate song creates another playlist entry`() throws {
        let (_, store) = try makeTempStore()
        let playlist = store.createPlaylist(name: "Songs")
        let song = PlaylistEntry(trackID: "123", title: "Test Song", artistName: "Artist", artworkURL: nil)

        store.addSong(song, to: playlist.id)
        store.addSong(song, to: playlist.id)

        #expect(store.playlist(for: playlist.id)?.songs.count == 2)
        #expect(store.playlist(for: playlist.id)?.songs.map(\.trackID) == ["123", "123"])
    }

    @Test
    func `Remove song from playlist`() throws {
        let (_, store) = try makeTempStore()
        let playlist = store.createPlaylist(name: "Songs")
        let song = PlaylistEntry(trackID: "123", title: "Test", artistName: "A", artworkURL: nil)
        store.addSong(song, to: playlist.id)

        store.removeSong(at: 0, from: playlist.id)

        #expect(store.playlist(for: playlist.id)?.songs.isEmpty == true)
    }

    @Test
    func `Move song reorders playlist`() throws {
        let (_, store) = try makeTempStore()
        let playlist = store.createPlaylist(name: "Songs")
        store.addSong(PlaylistEntry(trackID: "1", title: "A", artistName: "X", artworkURL: nil), to: playlist.id)
        store.addSong(PlaylistEntry(trackID: "2", title: "B", artistName: "X", artworkURL: nil), to: playlist.id)
        store.addSong(PlaylistEntry(trackID: "3", title: "C", artistName: "X", artworkURL: nil), to: playlist.id)

        store.moveSong(in: playlist.id, from: 2, to: 0)

        let names = store.playlist(for: playlist.id)?.songs.map(\.title)
        #expect(names == ["C", "A", "B"])
    }

    @Test
    func `Persistence round-trip preserves data`() throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()

        let store1 = PlaylistStore(database: database)
        let playlist = store1.createPlaylist(name: "Persisted")
        store1.addSong(
            PlaylistEntry(trackID: "42", title: "Saved Song", artistName: "Saved Artist", artworkURL: nil),
            to: playlist.id,
        )

        let store2 = PlaylistStore(database: database)
        let userPlaylists2 = store2.playlists.filter { $0.id != Playlist.likedSongsPlaylistID }
        #expect(userPlaylists2.count == 1)
        #expect(userPlaylists2.first?.name == "Persisted")
        #expect(userPlaylists2.first?.songs.first?.title == "Saved Song")
    }

    @Test
    func `Import playlist persists provided cover and entries`() throws {
        let (_, store) = try makeTempStore()

        let playlist = store.importPlaylist(
            name: "Imported",
            coverImageData: Data([0x0A, 0x0B]),
            entries: [
                PlaylistEntry(
                    trackID: "track-1",
                    title: "Imported Song",
                    artistName: "Artist",
                    albumID: "album-1",
                    albumTitle: "Album",
                    durationMillis: 90000,
                    trackNumber: 3,
                ),
            ],
        )

        #expect(store.playlist(for: playlist.id)?.name == "Imported")
        #expect(store.playlist(for: playlist.id)?.coverImageData == Data([0x0A, 0x0B]))
        #expect(store.playlist(for: playlist.id)?.songs.map(\.trackID) == ["track-1"])
        #expect(store.playlist(for: playlist.id)?.songs.first?.durationMillis == 90000)
        #expect(store.playlist(for: playlist.id)?.songs.first?.trackNumber == 3)
    }

    @Test
    func `Liked toggle adds song to liked playlist`() throws {
        let (_, store) = try makeTempStore()
        let song = PlaylistEntry(trackID: "liked-track", title: "Liked Track", artistName: "Artist", artworkURL: nil)

        #expect(store.likedSongsPlaylist() != nil)
        #expect(store.likedSongsPlaylist()?.songs.isEmpty == true)
        #expect(store.isLiked(trackID: song.trackID) == false)
        #expect(store.toggleLiked(song) == .liked)
        #expect(store.isLiked(trackID: song.trackID) == true)

        let playlist = store.likedSongsPlaylist()
        #expect(playlist?.id == Playlist.likedSongsPlaylistID)
        #expect(playlist?.coverImageData != nil)
        #expect(playlist?.songs.map(\.trackID) == [song.trackID])
    }

    @Test
    func `Liked toggle deletes liked playlist when last song is removed`() throws {
        let (_, store) = try makeTempStore()
        let song = PlaylistEntry(trackID: "missing-liked", title: "Missing", artistName: "Artist", artworkURL: nil)

        #expect(store.toggleLiked(song) == .liked)
        #expect(store.likedSongsPlaylist() != nil)
        #expect(store.toggleLiked(song) == .unliked)
        #expect(store.likedSongsPlaylist() == nil)
        #expect(store.isLiked(trackID: song.trackID) == false)
    }

    @Test
    func `Removing last song from liked playlist deletes the playlist`() throws {
        let (_, store) = try makeTempStore()
        let song = PlaylistEntry(trackID: "liked-song", title: "Song", artistName: "Artist", artworkURL: nil)

        #expect(store.toggleLiked(song) == .liked)
        let playlist = store.likedSongsPlaylist()
        #expect(playlist?.songs.count == 1)

        if let playlist {
            store.removeSong(at: 0, from: playlist.id)
        }

        #expect(store.likedSongsPlaylist() == nil)
        #expect(store.isLiked(trackID: song.trackID) == false)
    }
}
