import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

struct CarPlayContentBuilderTests {
    private let roomyLimits = CarPlayListLimits(maximumItemCount: 500, maximumSectionCount: 10)

    // MARK: - Albums

    @Test
    func `albums list leads with the recently played albums`() {
        let albums = [makeAlbum("a", title: "Alpha"), makeAlbum("b", title: "Beta"), makeAlbum("c", title: "Gamma")]

        let content = CarPlayContentBuilder.albums(albums, recentlyPlayed: [albums[2]], limits: roomyLimits)

        #expect(content.sections.count == 2)
        #expect(content.sections[0].header == String(localized: "Recently Played"))
        #expect(content.sections[0].rows.map(\.title) == ["Gamma"])
        #expect(content.sections[1].rows.map(\.title) == ["Alpha", "Beta", "Gamma"])
        #expect(!content.rows.contains { !$0.opensDetail })
    }

    @Test
    func `albums list has one plain section before anything is played`() {
        let albums = [makeAlbum("a", title: "Alpha"), makeAlbum("b", title: "Beta")]

        let content = CarPlayContentBuilder.albums(albums, recentlyPlayed: [], limits: roomyLimits)

        #expect(content.sections.count == 1)
        #expect(content.sections[0].header == nil)
        #expect(content.rows.map(\.title) == ["Alpha", "Beta"])
    }

    @Test
    func `recently played shows at most five albums`() {
        let albums = (0 ..< 8).map { makeAlbum("album-\($0)", title: "Album \($0)") }

        let content = CarPlayContentBuilder.albums(albums, recentlyPlayed: albums, limits: roomyLimits)

        #expect(content.sections[0].rows.count == CarPlayContentBuilder.recentlyPlayedAlbumLimit)
        #expect(content.sections[1].rows.count == 8)
        #expect(Set(content.rows.map(\.id)).count == content.rows.count)
    }

    @Test
    func `albums without a title or artist read as unknown`() {
        let album = AlbumGroup(albumID: "x", albumTitle: "", artistName: "", trackCount: 1, totalDurationSeconds: 60)

        let row = CarPlayContentBuilder.albums([album], recentlyPlayed: [], limits: roomyLimits).rows[0]

        #expect(row.title == String(localized: "Unknown Album"))
        #expect(row.detail == String(localized: "Unknown Artist"))
    }

    @Test
    func `empty library shows the empty albums message`() {
        let content = CarPlayContentBuilder.albums([], recentlyPlayed: [], limits: roomyLimits)

        #expect(content.isEmpty)
        #expect(content.emptyTitle == String(localized: "No Albums Yet"))
        #expect(content.emptySubtitle == String(localized: "Albums you save will appear here"))
    }

    // MARK: - Album Detail

    @Test
    func `album detail offers play and shuffle before its songs`() {
        let album = makeAlbum("alb", title: "Northern Lines", artist: "Aurora Fields")
        let tracks = [
            makeTrack("t1", title: "First", artist: "Aurora Fields", albumID: "alb"),
            makeTrack("t2", title: "Second", artist: "Aurora Fields", albumID: "alb"),
        ]

        let content = CarPlayContentBuilder.albumDetail(album: album, albumID: "alb", tracks: tracks, limits: roomyLimits)

        #expect(content.title == "Northern Lines")
        #expect(content.sections.count == 2)
        #expect(content.sections[0].rows.map(\.title) == [String(localized: "Play"), String(localized: "Shuffle")])
        #expect(content.sections[0].rows[0].action == .playAlbum(albumID: "alb", startTrackID: nil, shuffle: false))
        #expect(content.sections[0].rows[1].action == .playAlbum(albumID: "alb", startTrackID: nil, shuffle: true))
        #expect(content.sections[0].rows.map(\.artwork) == [.symbol("play.fill"), .symbol("shuffle")])
        #expect(content.sections[1].rows.map(\.title) == ["First", "Second"])
        #expect(content.sections[1].rows[1].action == .playAlbum(albumID: "alb", startTrackID: "t2", shuffle: false))
    }

    @Test
    func `album detail names only guest artists`() {
        let album = makeAlbum("alb", title: "Album", artist: "Main")
        let tracks = [
            makeTrack("t1", artist: "Main", albumID: "alb"),
            makeTrack("t2", artist: "Guest", albumID: "alb"),
        ]

        let rows = CarPlayContentBuilder.albumDetail(album: album, albumID: "alb", tracks: tracks, limits: roomyLimits)
            .sections[1].rows

        #expect(rows[0].detail == nil)
        #expect(rows[1].detail == "Guest")
    }

    @Test
    func `album songs mark the playing song but play rows do not`() {
        let tracks = [makeTrack("t1", albumID: "alb")]

        let content = CarPlayContentBuilder.albumDetail(album: nil, albumID: "alb", tracks: tracks, limits: roomyLimits)

        #expect(content.sections[0].rows.allSatisfy { $0.trackID == nil })
        #expect(content.sections[1].rows[0].trackID == "t1")
    }

    @Test
    func `an album without songs shows the empty message instead of play rows`() {
        let content = CarPlayContentBuilder.albumDetail(album: nil, albumID: "gone", tracks: [], limits: roomyLimits)

        #expect(content.isEmpty)
        #expect(content.title == String(localized: "Unknown Album"))
        #expect(content.emptyTitle == String(localized: "No Songs Yet"))
    }

    // MARK: - Songs

    @Test
    func `songs list starts with shuffle for the whole library`() {
        let tracks = [makeTrack("t1", title: "One"), makeTrack("t2", title: "Two")]

        let content = CarPlayContentBuilder.songs(tracks, limits: roomyLimits)

        #expect(content.sections[0].rows.map(\.title) == [String(localized: "Shuffle")])
        #expect(content.sections[0].rows[0].action == .playLibrary(startTrackID: nil, shuffle: true))
        #expect(content.sections[1].rows.map(\.title) == ["One", "Two"])
        #expect(content.sections[1].rows[1].action == .playLibrary(startTrackID: "t2", shuffle: false))
    }

    @Test
    func `song rows show the artist and album`() {
        let track = makeTrack("t1", artist: "Cobalt Avenue", albumTitle: "Night Drive")

        let row = CarPlayContentBuilder.songs([track], limits: roomyLimits).sections[1].rows[0]

        #expect(row.detail == ["Cobalt Avenue", "Night Drive"].joinedForDisplay)
    }

    @Test
    func `empty library shows the empty songs message without a shuffle row`() {
        let content = CarPlayContentBuilder.songs([], limits: roomyLimits)

        #expect(content.isEmpty)
        #expect(content.emptyTitle == String(localized: "No Songs Yet"))
        #expect(content.emptySubtitle == String(localized: "Songs you save will appear here"))
    }

    // MARK: - Playlists

    @Test
    func `playlists list puts liked songs first and keeps the rest in order`() {
        let road = Playlist(name: "Road Trip")
        let liked = Playlist(id: Playlist.likedSongsPlaylistID, name: "Liked Songs")
        let focus = Playlist(name: "Focus")

        let content = CarPlayContentBuilder.playlists([road, liked, focus], limits: roomyLimits)

        #expect(content.rows.map(\.title) == ["Liked Songs", "Road Trip", "Focus"])
        #expect(!content.rows.contains { !$0.opensDetail })
    }

    @Test
    func `playlist rows count their songs`() {
        let one = Playlist(name: "One", entries: [makeMockPlaylistEntry(trackID: "a", title: "A")])
        let two = Playlist(name: "Two", entries: [
            makeMockPlaylistEntry(trackID: "a", title: "A"),
            makeMockPlaylistEntry(trackID: "b", title: "B"),
        ])

        let rows = CarPlayContentBuilder.playlists([one, two], limits: roomyLimits).rows

        #expect(rows[0].detail == String(localized: "1 song"))
        #expect(rows[1].detail == String(localized: "\(2) songs"))
    }

    @Test
    func `no playlists shows the empty playlists message`() {
        let content = CarPlayContentBuilder.playlists([], limits: roomyLimits)

        #expect(content.isEmpty)
        #expect(content.emptyTitle == String(localized: "No Playlists Yet"))
    }

    @Test
    func `playlist detail offers play and shuffle, and each song plays from its position`() {
        let playlist = Playlist(name: "Road Trip", entries: [
            makeMockPlaylistEntry(trackID: "a", title: "A"),
            makeMockPlaylistEntry(trackID: "b", title: "B"),
            makeMockPlaylistEntry(trackID: "a", title: "A"),
        ])

        let content = CarPlayContentBuilder.playlistDetail(playlist, limits: roomyLimits)

        #expect(content.title == "Road Trip")
        #expect(content.sections[0].rows[0].action == .playPlaylist(id: playlist.id, startIndex: nil, shuffle: false))
        #expect(content.sections[0].rows[1].action == .playPlaylist(id: playlist.id, startIndex: nil, shuffle: true))
        let songs = content.sections[1].rows
        #expect(songs.map(\.title) == ["A", "B", "A"])
        #expect(songs[2].action == .playPlaylist(id: playlist.id, startIndex: 2, shuffle: false))
        #expect(Set(songs.map(\.id)).count == 3)
    }

    // MARK: - Up Next

    @Test
    func `up next starts at the playing song`() {
        let queue = ["q0", "q1", "q2", "q3"].map { PlaybackTrack(id: $0, title: $0.uppercased(), artistName: "Artist") }

        let content = CarPlayContentBuilder.upNext(queue: queue, playerIndex: 1, limits: roomyLimits)

        #expect(content.rows.map(\.title) == ["Q1", "Q2", "Q3"])
        #expect(content.rows.map(\.action) == [.skipToQueueIndex(1), .skipToQueueIndex(2), .skipToQueueIndex(3)])
        #expect(content.rows[0].trackID == "q1")
    }

    @Test
    func `up next is empty when nothing is playing`() {
        let queue = [PlaybackTrack(id: "q0", title: "Q0", artistName: "Artist")]

        let content = CarPlayContentBuilder.upNext(queue: queue, playerIndex: nil, limits: roomyLimits)

        #expect(content.isEmpty)
        #expect(content.emptyTitle == String(localized: "Queue is Empty"))
    }

    // MARK: - Limits

    @Test
    func `lists stop at the car's item limit across sections`() {
        let tracks = (0 ..< 30).map { makeTrack("t\($0)", title: "Song \($0)") }
        let limits = CarPlayListLimits(maximumItemCount: 12, maximumSectionCount: 10)

        let content = CarPlayContentBuilder.songs(tracks, limits: limits)

        #expect(content.rows.count == 12)
        #expect(content.sections[0].rows.count == 1)
        #expect(content.sections[1].rows.count == 11)
    }

    @Test
    func `lists stop at the car's section limit`() {
        let sections = (0 ..< 5).map { index in
            CarPlaySection(rows: [CarPlayRow(id: "\(index)", title: "\(index)", action: .skipToQueueIndex(index))])
        }

        let fitted = CarPlayContentBuilder.fitted(sections, to: CarPlayListLimits(maximumItemCount: 100, maximumSectionCount: 2))

        #expect(fitted.count == 2)
        #expect(fitted.flatMap(\.rows).map(\.title) == ["0", "1"])
    }

    @Test
    func `sections left without rows are dropped`() {
        let sections = [
            CarPlaySection(header: "Empty", rows: []),
            CarPlaySection(rows: [CarPlayRow(id: "a", title: "A", action: .skipToQueueIndex(0))]),
            CarPlaySection(rows: [CarPlayRow(id: "b", title: "B", action: .skipToQueueIndex(1))]),
        ]

        let fitted = CarPlayContentBuilder.fitted(sections, to: CarPlayListLimits(maximumItemCount: 1, maximumSectionCount: 10))

        #expect(fitted.count == 1)
        #expect(fitted[0].rows.map(\.id) == ["a"])
    }

    // MARK: - Search

    @Test
    func `search lists albums, then playlists, then songs`() {
        let albums = [makeAlbum("night", title: "Night Drive", artist: "Cobalt Avenue"), makeAlbum("moon", title: "Paper Moons")]
        let playlists = [Playlist(name: "Night Songs"), Playlist(name: "Morning")]
        let tracks = [makeTrack("t1", title: "Night Call"), makeTrack("t2", title: "Night Bus")]

        let rows = CarPlayContentBuilder.searchResults(
            query: " night ",
            albums: albums,
            playlists: playlists,
            matchingTracks: tracks,
            maximumCount: 50,
        )

        #expect(rows.map(\.title) == ["Night Drive", "Night Songs", "Night Call", "Night Bus"])
        #expect(rows[0].action == .openAlbum(albumID: "night"))
        #expect(rows[1].action == .openPlaylist(id: playlists[0].id))
        #expect(rows[3].action == .playTracks(trackIDs: ["t1", "t2"], startTrackID: "t2"))
    }

    @Test
    func `search finds albums by artist`() {
        let albums = [makeAlbum("night", title: "Night Drive", artist: "Cobalt Avenue")]

        let rows = CarPlayContentBuilder.searchResults(
            query: "cobalt",
            albums: albums,
            playlists: [],
            matchingTracks: [],
            maximumCount: 50,
        )

        #expect(rows.map(\.title) == ["Night Drive"])
    }

    @Test
    func `search results stop at the maximum count`() {
        let tracks = (0 ..< 10).map { makeTrack("t\($0)", title: "Song \($0)") }

        let rows = CarPlayContentBuilder.searchResults(
            query: "song",
            albums: [],
            playlists: [],
            matchingTracks: tracks,
            maximumCount: 4,
        )

        #expect(rows.count == 4)
    }

    @Test
    func `a blank search finds nothing`() {
        let rows = CarPlayContentBuilder.searchResults(
            query: "   ",
            albums: [makeAlbum("a", title: "Alpha")],
            playlists: [Playlist(name: "Alpha Mix")],
            matchingTracks: [makeTrack("t1")],
            maximumCount: 50,
        )

        #expect(rows.isEmpty)
    }

    // MARK: - Helpers

    private func makeAlbum(_ id: String, title: String, artist: String = "Artist") -> AlbumGroup {
        AlbumGroup(
            albumID: id,
            albumTitle: title,
            artistName: artist,
            trackCount: 1,
            totalDurationSeconds: 180,
        )
    }

    private func makeTrack(
        _ id: String,
        title: String = "Song",
        artist: String = "Artist",
        albumID: String = "album-1",
        albumTitle: String = "Album",
    ) -> AudioTrackRecord {
        AudioTrackRecord(
            trackID: id,
            albumID: albumID,
            fileExtension: "m4a",
            relativePath: "\(artist)/\(albumTitle)/\(id).m4a",
            fileSizeBytes: 1024,
            fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            durationSeconds: 180,
            title: title,
            artistName: artist,
            albumTitle: albumTitle,
        )
    }
}
