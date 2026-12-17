//
//  IntentCurrentSongTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// Like and Add to Playlist act on the song Now Playing shows. Like only
/// ever likes; Add to Playlist asks first, then adds a song again, as the
/// menu does.
@MainActor
@Suite(.serialized)
struct IntentCurrentSongTests {
    /// Answers every Add to Playlist question with `answer` and keeps what
    /// was asked.
    @MainActor
    private final class Questions {
        var asked: [[String]] = []
        let answer: Bool

        init(answer: Bool = true) {
            self.answer = answer
        }

        func confirm(_ song: String, _ playlist: String) -> Bool {
            asked.append([song, playlist])
            return answer
        }
    }

    private static let library = [
        intentTrack("a1", title: "Night Drive", artist: "Alpha", album: "First Light", albumID: "album-a", trackNumber: 1),
        intentTrack("a2", title: "Morning", artist: "Alpha", album: "First Light", albumID: "album-a", trackNumber: 2),
    ]

    private func likedIDs(_ fixture: IntentLibraryFixture) -> [String] {
        fixture.playlistStore.likedSongsPlaylist()?.songs.map(\.trackID) ?? []
    }

    @Test
    func `both need a song playing`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Road", trackIDs: [])

        #expect(throws: IntentFailure.nothingPlaying) { try fixture.actions.likeCurrentSong() }
        let questions = Questions()
        await #expect(throws: IntentFailure.nothingPlaying) {
            try await fixture.actions.addCurrentSong(toPlaylist: playlist.id, confirm: questions.confirm)
        }
        #expect(questions.asked.isEmpty)
        #expect(likedIDs(fixture).isEmpty)
    }

    @Test
    func `liking twice keeps the song liked`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        try await fixture.actions.playAlbum(id: "album-a", shuffle: false)

        #expect(try fixture.actions.likeCurrentSong() == .liked(title: "Night Drive"))
        #expect(likedIDs(fixture) == ["a1"])
        #expect(fixture.controller.isLiked(trackID: "a1"))

        #expect(try fixture.actions.likeCurrentSong() == .alreadyLiked(title: "Night Drive"))
        #expect(likedIDs(fixture) == ["a1"])
        #expect(fixture.controller.isLiked(trackID: "a1"))
    }

    @Test
    func `a song liked in the app is already liked`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        try await fixture.actions.playAlbum(id: "album-a", shuffle: false)
        #expect(fixture.controller.toggleLikedCurrentTrack() == .liked)

        #expect(try fixture.actions.likeCurrentSong() == .alreadyLiked(title: "Night Drive"))
        #expect(likedIDs(fixture) == ["a1"])
    }

    @Test
    func `adding asks first, then appends the song every time`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Road", trackIDs: ["a2"])
        try await fixture.actions.playAlbum(id: "album-a", shuffle: false)
        let questions = Questions()

        let first = try await fixture.actions.addCurrentSong(toPlaylist: playlist.id, confirm: questions.confirm)
        let second = try await fixture.actions.addCurrentSong(toPlaylist: playlist.id, confirm: questions.confirm)

        #expect(questions.asked == [["Night Drive", "Road"], ["Night Drive", "Road"]])
        #expect(first == .added(song: "Night Drive", playlist: "Road"))
        #expect(second == first)
        let songs = try #require(fixture.playlistStore.playlist(for: playlist.id)).songs
        #expect(songs.map(\.trackID) == ["a2", "a1", "a1"])
        #expect(Set(songs.map(\.entryID)).count == 3)
    }

    @Test
    func `a deleted playlist is not added to`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Road", trackIDs: [])
        try await fixture.actions.playAlbum(id: "album-a", shuffle: false)
        fixture.playlistStore.deletePlaylist(id: playlist.id)

        let questions = Questions()
        await #expect(throws: IntentFailure.playlistNotFound) {
            try await fixture.actions.addCurrentSong(toPlaylist: playlist.id, confirm: questions.confirm)
        }
        #expect(questions.asked.isEmpty)
    }

    @Test
    func `a playlist deleted while asking is not added to`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Road", trackIDs: [])
        try await fixture.actions.playAlbum(id: "album-a", shuffle: false)

        await #expect(throws: IntentFailure.playlistNotFound) {
            try await fixture.actions.addCurrentSong(toPlaylist: playlist.id) { _, _ in
                fixture.playlistStore.deletePlaylist(id: playlist.id)
                return true
            }
        }
        #expect(fixture.playlistStore.playlist(for: playlist.id) == nil)
    }

    @Test
    func `answering no writes nothing`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Road", trackIDs: ["a2"])
        try await fixture.actions.playAlbum(id: "album-a", shuffle: false)
        let questions = Questions(answer: false)

        let outcome = try await fixture.actions.addCurrentSong(toPlaylist: playlist.id, confirm: questions.confirm)
        let liking = try await fixture.actions.addCurrentSong(
            toPlaylist: Playlist.likedSongsPlaylistID,
            confirm: questions.confirm,
        )

        #expect(outcome == .declined(song: "Night Drive", playlist: "Road"))
        #expect(liking == .declined(song: "Night Drive", playlist: fixture.playlistStore.likedSongsPlaylistDefaultName))
        #expect(questions.asked.count == 2)
        #expect(try #require(fixture.playlistStore.playlist(for: playlist.id)).songs.map(\.trackID) == ["a2"])
        #expect(likedIDs(fixture).isEmpty)
        #expect(!fixture.controller.isLiked(trackID: "a1"))
    }

    @Test
    func `cancelling the question writes nothing`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let playlist = try fixture.makePlaylist("Road", trackIDs: ["a2"])
        try await fixture.actions.playAlbum(id: "album-a", shuffle: false)

        await #expect(throws: CancellationError.self) {
            try await fixture.actions.addCurrentSong(toPlaylist: playlist.id) { _, _ in
                throw CancellationError()
            }
        }
        await #expect(throws: CancellationError.self) {
            try await fixture.actions.addCurrentSong(toPlaylist: Playlist.likedSongsPlaylistID) { _, _ in
                throw CancellationError()
            }
        }

        #expect(try #require(fixture.playlistStore.playlist(for: playlist.id)).songs.map(\.trackID) == ["a2"])
        #expect(likedIDs(fixture).isEmpty)
        #expect(!fixture.controller.isLiked(trackID: "a1"))
    }

    @Test
    func `adding to Liked Songs likes the song once and asks only then`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        try await fixture.actions.playAlbum(id: "album-a", shuffle: false)
        let questions = Questions()

        let first = try await fixture.actions.addCurrentSong(
            toPlaylist: Playlist.likedSongsPlaylistID,
            confirm: questions.confirm,
        )
        let second = try await fixture.actions.addCurrentSong(
            toPlaylist: Playlist.likedSongsPlaylistID,
            confirm: questions.confirm,
        )

        #expect(first == .liked(.liked(title: "Night Drive")))
        #expect(second == .liked(.alreadyLiked(title: "Night Drive")))
        #expect(questions.asked == [["Night Drive", fixture.playlistStore.likedSongsPlaylistDefaultName]])
        #expect(likedIDs(fixture) == ["a1"])
    }
}
