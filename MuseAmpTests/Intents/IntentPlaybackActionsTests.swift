//
//  IntentPlaybackActionsTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import MuseAmpPlayerKit
import Testing

/// The playback App Intents start the same queues as CarPlay rows and the
/// library menus, and say why when they cannot.
@MainActor
@Suite(.serialized)
struct IntentPlaybackActionsTests {
    private static let library = [
        intentTrack("a1", title: "Night Drive", artist: "Alpha", album: "First Light", albumID: "album-a", trackNumber: 1),
        intentTrack("a2", title: "Morning", artist: "Alpha", album: "First Light", albumID: "album-a", trackNumber: 2),
        intentTrack("b1", title: "Harbor", artist: "Beta", album: "Coast", albumID: "album-b", trackNumber: 1),
    ]

    @Test
    func `a playlist plays from the top with the playlist as its source`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Road", trackIDs: ["b1", "a2"])

        let played = try await fixture.actions.playPlaylist(id: playlist.id, shuffle: false)

        #expect(played.id == playlist.id)
        #expect(fixture.queueIDs == ["b1", "a2"])
        #expect(fixture.controller.latestSnapshot.currentTrack?.id == "b1")
        #expect(fixture.source == .playlist(playlist.id))
        #expect(fixture.controller.latestSnapshot.shuffled == false)
    }

    @Test
    func `shuffling a playlist shuffles the whole queue`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Road", trackIDs: ["a1", "a2", "b1"])

        try await fixture.actions.playPlaylist(id: playlist.id, shuffle: true)

        #expect(Set(fixture.queueIDs) == ["a1", "a2", "b1"])
        #expect(fixture.controller.latestSnapshot.shuffled)
        #expect(fixture.source == .playlist(playlist.id))
    }

    @Test
    func `Liked Songs plays through its fixed ID`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let liked = try #require(fixture.database.trackOrNil(byID: "a1"))
        #expect(fixture.playlistStore.toggleLiked(liked.playlistEntry) == .liked)

        try await fixture.actions.playPlaylist(id: Playlist.likedSongsPlaylistID, shuffle: true)

        #expect(fixture.queueIDs == ["a1"])
        #expect(fixture.source == .playlist(Playlist.likedSongsPlaylistID))
    }

    @Test
    func `a missing, empty or undownloaded playlist does not touch the queue`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let empty = try fixture.makePlaylist("Empty", trackIDs: [])
        let remote = fixture.playlistStore.createPlaylist(name: "Remote")
        #expect(fixture.playlistStore.addSongs([makeMockPlaylistEntry(trackID: "server-only", title: "Elsewhere")], to: remote.id))

        await #expect(throws: IntentFailure.playlistNotFound) {
            try await fixture.actions.playPlaylist(id: UUID(), shuffle: false)
        }
        await #expect(throws: IntentFailure.emptyPlaylist) {
            try await fixture.actions.playPlaylist(id: empty.id, shuffle: false)
        }
        await #expect(throws: IntentFailure.notDownloaded) {
            try await fixture.actions.playPlaylist(id: remote.id, shuffle: false)
        }
        #expect(fixture.queueIDs.isEmpty)
    }

    @Test
    func `only the downloaded songs of a playlist play`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Mixed", trackIDs: ["a1"])
        #expect(fixture.playlistStore.addSongs([makeMockPlaylistEntry(trackID: "server-only", title: "Elsewhere")], to: playlist.id))

        try await fixture.actions.playPlaylist(id: playlist.id, shuffle: false)

        #expect(fixture.queueIDs == ["a1"])
    }

    @Test
    func `shuffle all plays every song with the library as its source`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)

        try await fixture.actions.shuffleLibrary()

        #expect(Set(fixture.queueIDs) == ["a1", "a2", "b1"])
        #expect(fixture.controller.latestSnapshot.shuffled)
        #expect(fixture.source == .library)
    }

    @Test
    func `shuffle all on an empty library says so`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: [])

        await #expect(throws: IntentFailure.emptyLibrary) {
            try await fixture.actions.shuffleLibrary()
        }
    }

    @Test
    func `an album plays in track order with the album as its source`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)

        try await fixture.actions.playAlbum(id: "album-a", shuffle: false)

        #expect(fixture.queueIDs == ["a1", "a2"])
        #expect(fixture.source == .album(id: "album-a"))

        await #expect(throws: IntentFailure.albumNotFound) {
            try await fixture.actions.playAlbum(id: "gone", shuffle: false)
        }
        #expect(fixture.queueIDs == ["a1", "a2"])
    }

    @Test
    func `an artist plays the artist page queue`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let alpha = try #require(try fixture.manager.artists().rows.first { $0.name == "Alpha" })
        let expected = try fixture.manager.artistPlaybackQueue(key: alpha.key).map(\.trackID)

        try await fixture.actions.playArtist(key: alpha.key, name: alpha.name, shuffle: false)

        #expect(fixture.queueIDs == expected)
        #expect(Set(fixture.queueIDs) == ["a1", "a2"])
        #expect(fixture.source == .adHoc(name: "Alpha"))
    }

    @Test
    func `the unknown or a removed artist plays nothing`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)

        await #expect(throws: IntentFailure.artistNotFound) {
            try await fixture.actions.playArtist(key: "", name: "", shuffle: false)
        }
        await #expect(throws: IntentFailure.artistNotFound) {
            try await fixture.actions.playArtist(key: "nobody", name: "Nobody", shuffle: true)
        }
        #expect(fixture.queueIDs.isEmpty)
    }

    @Test
    func `a song plays in its album, with the album's later songs after it`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)

        try await fixture.actions.playSong(id: "a1")
        #expect(fixture.controller.latestSnapshot.currentTrack?.id == "a1")
        #expect(fixture.queueIDs == ["a1", "a2"])
        #expect(fixture.source == .album(id: "album-a"))

        // As a tap on the album page: earlier songs are not shown as played.
        try await fixture.actions.playSong(id: "a2")
        #expect(fixture.controller.latestSnapshot.currentTrack?.id == "a2")
        #expect(fixture.queueIDs == ["a2"])

        await #expect(throws: IntentFailure.songNotFound) {
            try await fixture.actions.playSong(id: "gone")
        }
        #expect(fixture.controller.latestSnapshot.currentTrack?.id == "a2")
    }

    @Test
    func `controls act on the queue and need one`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let actions = fixture.actions

        #expect(throws: IntentFailure.nothingPlaying) { try actions.togglePlayPause() }
        #expect(throws: IntentFailure.nothingPlaying) { try actions.resume() }
        #expect(throws: IntentFailure.nothingPlaying) { try actions.next() }
        #expect(throws: IntentFailure.nothingPlaying) { try actions.previous() }
        actions.pause()

        try await actions.playAlbum(id: "album-a", shuffle: false)
        #expect(fixture.controller.latestSnapshot.state == .playing)

        try actions.togglePlayPause()
        #expect(fixture.controller.latestSnapshot.state == .paused)
        try actions.resume()
        #expect(fixture.controller.latestSnapshot.state == .playing)
        actions.pause()
        #expect(fixture.controller.latestSnapshot.state == .paused)

        try actions.next()
        #expect(fixture.controller.latestSnapshot.currentTrack?.id == "a2")
        try actions.previous()
        #expect(fixture.controller.latestSnapshot.currentTrack?.id == "a1")
    }
}
