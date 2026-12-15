import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

struct LibrarySortOrderTests {
    // MARK: - Albums

    @Test
    func `albums by title ignore case`() {
        let albums = [makeAlbum("b", title: "beta"), makeAlbum("a", title: "Alpha"), makeAlbum("c", title: "Gamma")]

        let sorted = LibrarySortOrder.sortedAlbums(albums, by: .album, albumLastPlayedDates: [:])

        #expect(sorted.map(\.albumID) == ["a", "b", "c"])
    }

    @Test
    func `albums by recently played put the latest play first and the rest by title`() {
        let albums = [
            makeAlbum("z", title: "Zulu"),
            makeAlbum("a", title: "Alpha"),
            makeAlbum("m", title: "Mike"),
            makeAlbum("b", title: "Bravo"),
        ]
        let played: [String: Date] = [
            "m": Date(timeIntervalSince1970: 100),
            "z": Date(timeIntervalSince1970: 200),
        ]

        let sorted = LibrarySortOrder.sortedAlbums(albums, by: .recentlyPlayed, albumLastPlayedDates: played)

        #expect(sorted.map(\.albumID) == ["z", "m", "a", "b"])
    }

    @Test
    func `albums by song count put the largest album first`() {
        let albums = [
            makeAlbum("small", title: "Small", trackCount: 2),
            makeAlbum("large", title: "Large", trackCount: 9),
            makeAlbum("mid", title: "Mid", trackCount: 5),
        ]

        let sorted = LibrarySortOrder.sortedAlbums(albums, by: .trackCount, albumLastPlayedDates: [:])

        #expect(sorted.map(\.albumID) == ["large", "mid", "small"])
    }

    // MARK: - Songs

    @Test
    func `songs by artist group each artist's albums and titles`() {
        let tracks = [
            makeTrack("3", title: "B Song", artist: "Beta", album: "One"),
            makeTrack("2", title: "Z Song", artist: "Alpha", album: "Two"),
            makeTrack("1", title: "A Song", artist: "Alpha", album: "Two"),
            makeTrack("0", title: "Y Song", artist: "Alpha", album: "One"),
        ]

        let sorted = LibrarySortOrder.sortedTracks(tracks, by: .artist, trackLastPlayedDates: [:])

        #expect(sorted.map(\.trackID) == ["0", "1", "2", "3"])
    }

    @Test
    func `songs by recently played use each song's own last play`() {
        let tracks = [
            makeTrack("a", title: "Alpha"),
            makeTrack("b", title: "Bravo"),
            makeTrack("c", title: "Charlie"),
        ]
        let played: [String: Date] = ["c": Date(timeIntervalSince1970: 50)]

        let sorted = LibrarySortOrder.sortedTracks(tracks, by: .recentlyPlayed, trackLastPlayedDates: played)

        #expect(sorted.map(\.trackID) == ["c", "a", "b"])
    }

    // MARK: - Playlists

    @Test
    func `playlists by recently modified put the latest change first`() {
        let old = Playlist(name: "Old", updatedAt: Date(timeIntervalSince1970: 10))
        let new = Playlist(name: "New", updatedAt: Date(timeIntervalSince1970: 30))
        let mid = Playlist(name: "Mid", updatedAt: Date(timeIntervalSince1970: 20))

        let sorted = LibrarySortOrder.sortedPlaylists([old, new, mid], by: .recentlyModified)

        #expect(sorted.map(\.name) == ["New", "Mid", "Old"])
    }

    @Test
    func `playlists by name ignore case`() {
        let sorted = LibrarySortOrder.sortedPlaylists(
            [Playlist(name: "road"), Playlist(name: "Focus"), Playlist(name: "Chill")],
            by: .name,
        )

        #expect(sorted.map(\.name) == ["Chill", "Focus", "road"])
    }

    // MARK: - Helpers

    private func makeAlbum(_ id: String, title: String, trackCount: Int = 1) -> AlbumGroup {
        AlbumGroup(
            albumID: id,
            albumTitle: title,
            artistName: "Artist",
            trackCount: trackCount,
            totalDurationSeconds: 180,
        )
    }

    private func makeTrack(
        _ id: String,
        title: String,
        artist: String = "Artist",
        album: String = "Album",
    ) -> AudioTrackRecord {
        AudioTrackRecord(
            trackID: id,
            albumID: album,
            fileExtension: "m4a",
            relativePath: "\(artist)/\(album)/\(id).m4a",
            fileSizeBytes: 1024,
            fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            durationSeconds: 180,
            title: title,
            artistName: artist,
            albumTitle: album,
        )
    }
}
