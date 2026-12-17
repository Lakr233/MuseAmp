//
//  IntentLibraryLookupTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// The entity queries behind Shortcuts pickers and Siri phrases: by ID,
/// by text (folded like Search), and short suggestion lists.
@MainActor
@Suite(.serialized)
struct IntentLibraryLookupTests {
    private static let library = [
        intentTrack("t1", title: "晚风", artist: "王大文", album: "夜行", albumID: "album-night", trackNumber: 1),
        intentTrack("t2", title: "长街", artist: "王大文", album: "夜行", albumID: "album-night", trackNumber: 2),
        intentTrack("t3", title: "Harbor Lights", artist: "Beta Band", album: "Coast", albumID: "album-coast"),
        intentTrack("t4", title: "Demo", artist: "", album: "Tapes", albumID: "album-tapes"),
    ]

    @Test
    func `playlists resolve by ID and leave out deleted ones`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let road = try fixture.makePlaylist("Road Trip", trackIDs: ["t1"])

        let found = fixture.lookup.playlists(ids: [road.id, UUID(), Playlist.likedSongsPlaylistID])

        #expect(found.map(\.id) == [road.id, Playlist.likedSongsPlaylistID])
    }

    @Test
    func `playlists match typed text the way Search folds it`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let road = try fixture.makePlaylist("Road Trip", trackIDs: ["t1"])
        let night = try fixture.makePlaylist("夜晚開車", trackIDs: ["t2"])

        #expect(fixture.lookup.playlists(matching: "road").map(\.id) == [road.id])
        #expect(fixture.lookup.playlists(matching: "TRIP").map(\.id) == [road.id])
        // Simplified text finds a Traditional name.
        #expect(fixture.lookup.playlists(matching: "开车").map(\.id) == [night.id])
        #expect(fixture.lookup.playlists(matching: "   ").isEmpty)
    }

    @Test
    func `suggested playlists start with Liked Songs`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        _ = try fixture.makePlaylist("Road Trip", trackIDs: ["t1"])

        let suggested = fixture.lookup.suggestedPlaylists()

        #expect(suggested.first?.id == Playlist.likedSongsPlaylistID)
        #expect(suggested.contains { $0.name == "Road Trip" })
        #expect(suggested.count <= IntentLibraryLookup.suggestionLimit)
    }

    @Test
    func `albums resolve by ID and match title or artist`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let lookup = fixture.lookup

        let byID = try await lookup.albums(ids: ["album-coast", "missing", "album-night"])
        #expect(byID.map(\.albumID) == ["album-coast", "album-night"])

        #expect(try await lookup.albums(matching: "coast").map(\.albumID) == ["album-coast"])
        #expect(try await lookup.albums(matching: "王大文").map(\.albumID) == ["album-night"])
        // A near miss is found when nothing matches exactly.
        #expect(try await lookup.albums(matching: "coazt").map(\.albumID) == ["album-coast"])
    }

    @Test
    func `suggested albums put recently played ones first`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        fixture.playHistoryStore.recordPlay(trackID: "t3", albumID: "album-coast")

        let suggested = try await fixture.lookup.suggestedAlbums()

        #expect(suggested.first?.albumID == "album-coast")
        #expect(Set(suggested.map(\.albumID)) == ["album-coast", "album-night", "album-tapes"])
    }

    @Test
    func `the unknown artist is never an artist entity`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let lookup = fixture.lookup

        let matched = try await lookup.artists(matching: "王")
        #expect(matched.map(\.name) == ["王大文"])
        let key = try #require(matched.first?.key)
        #expect(try await lookup.artists(keys: [key, "", "nobody"]).map(\.key) == [key])

        let unknown = String(localized: "Unknown Artist")
        #expect(try await lookup.artists(matching: unknown).isEmpty)
        let suggested = try await lookup.suggestedArtists()
        #expect(!suggested.contains { $0.key.isEmpty })
        #expect(Set(suggested.map(\.name)) == ["王大文", "Beta Band"])
    }

    @Test
    func `suggested artists follow play history`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        fixture.playHistoryStore.recordPlay(trackID: "t3", albumID: "album-coast")

        let suggested = try await fixture.lookup.suggestedArtists()

        #expect(suggested.map(\.name) == ["Beta Band", "王大文"])
    }

    @Test
    @available(iOS 17.0, *)
    func `entities carry the IDs the intents play`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let road = try fixture.makePlaylist("Road Trip", trackIDs: ["t1", "t2"])
        let album = try #require(try await fixture.lookup.albums(ids: ["album-night"]).first)
        let artist = try #require(try await fixture.lookup.artists(matching: "Beta").first)

        let playlistEntity = PlaylistEntity(playlist: road)
        #expect(playlistEntity.id == road.id)
        #expect(playlistEntity.songCount == 2)
        let albumEntity = AlbumEntity(album: album)
        #expect(albumEntity.id == "album-night")
        #expect(albumEntity.title == "夜行")
        #expect(albumEntity.artistName == "王大文")
        let artistEntity = ArtistEntity(artist: artist)
        #expect(artistEntity.id == artist.key)
        #expect(artistEntity.name == "Beta Band")

        let tapes = try #require(try await fixture.lookup.albums(ids: ["album-tapes"]).first)
        #expect(AlbumEntity(album: tapes).artistName.isEmpty)
    }

    @Test
    @available(iOS 17.0, *)
    func `song counts use the singular for one song`() {
        #expect(PlaylistEntity(id: UUID(), name: "One", songCount: 1).displayRepresentation.subtitle?.key == "1 song")
        #expect(PlaylistEntity(id: UUID(), name: "Two", songCount: 2).displayRepresentation.subtitle?.key == "%lld songs")
        #expect(ArtistEntity(id: "a", name: "A", songCount: 1).displayRepresentation.subtitle?.key == "1 song")
        #expect(ArtistEntity(id: "b", name: "B", songCount: 0).displayRepresentation.subtitle?.key == "%lld songs")
    }

    @Test
    func `songs resolve by ID in order and match title, artist or album`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let lookup = fixture.lookup

        #expect(try await lookup.songs(ids: ["t3", "gone", "t1"]).map(\.trackID) == ["t3", "t1"])
        #expect(try await lookup.songs(matching: "harbor").map(\.trackID) == ["t3"])
        #expect(try await lookup.songs(matching: "晚風").map(\.trackID) == ["t1"])
        #expect(try await Set(lookup.songs(matching: "王大文").map(\.trackID)) == ["t1", "t2"])
        #expect(try await Set(lookup.songs(matching: "夜行").map(\.trackID)) == ["t1", "t2"])
        #expect(try await lookup.songs(matching: "").isEmpty)
    }

    @Test
    func `suggested songs put recently played ones first`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        fixture.playHistoryStore.recordPlay(trackID: "t2", albumID: "album-night")

        let suggested = try await fixture.lookup.suggestedSongs()

        #expect(suggested.first?.trackID == "t2")
        #expect(Set(suggested.map(\.trackID)) == ["t1", "t2", "t3", "t4"])
    }

    @Test
    @available(iOS 17.0, *)
    func `a song entity never shows an unknown artist placeholder`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: Self.library)
        let songs = try await fixture.lookup.songs(ids: ["t1", "t4"])

        let entities = songs.map(SongEntity.init(song:))

        #expect(entities.map(\.id) == ["t1", "t4"])
        #expect(entities.first?.artistName == "王大文")
        #expect(entities.first?.albumTitle == "夜行")
        #expect(entities.last?.artistName.isEmpty == true)
    }

    @Test
    func `recently played track IDs are newest first with a stable tie order`() {
        let base = Date(timeIntervalSince1970: 1000)
        let ids = IntentLibraryLookup.recentlyPlayedIDs(
            ["b": base, "a": base, "c": base.addingTimeInterval(5), "d": base.addingTimeInterval(-5)],
            limit: 3,
        )
        #expect(ids == ["c", "a", "b"])
    }
}
