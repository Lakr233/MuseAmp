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

    @Test
    func `albums show recently played as a shelf and every album as tiles`() {
        let albums = [makeAlbum("a", title: "Alpha"), makeAlbum("b", title: "Beta")]

        let played = CarPlayContentBuilder.albums(albums, recentlyPlayed: [albums[0]], limits: roomyLimits)
        let fresh = CarPlayContentBuilder.albums(albums, recentlyPlayed: [], limits: roomyLimits)

        #expect(played.sections.map(\.style) == [.shelf, .tiles])
        #expect(fresh.sections.map(\.style) == [.tiles])
        #expect(played.header == nil)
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
    func `album detail header carries the album artwork, names and playback actions`() {
        var album = makeAlbum("alb", title: "Northern Lines", artist: "Aurora Fields", artworkTrackID: "t2")
        let tracks = [
            makeTrack("t1", title: "First", artist: "Aurora Fields", albumID: "alb"),
            makeTrack("t2", title: "Second", artist: "Aurora Fields", albumID: "alb"),
        ]

        let content = CarPlayContentBuilder.albumDetail(album: album, albumID: "alb", tracks: tracks, limits: roomyLimits)
        let header = content.header

        #expect(header?.title == "Northern Lines")
        #expect(header?.subtitle == "Aurora Fields")
        #expect(header?.detail == String(localized: "\(2) songs"))
        #expect(header?.artwork == .track(id: "t2"))
        #expect(header?.buttons.map(\.title) == [String(localized: "Play"), String(localized: "Shuffle")])
        #expect(header?.buttons.map(\.action) == [
            .playAlbum(albumID: "alb", startTrackID: nil, shuffle: false),
            .playAlbum(albumID: "alb", startTrackID: nil, shuffle: true),
        ])
        #expect(content.sections.map(\.style) == [.playbackActions, .list])

        album = makeAlbum("alb", title: "Northern Lines", artist: "")
        let fallback = CarPlayContentBuilder.albumDetail(album: album, albumID: "alb", tracks: tracks, limits: roomyLimits)
        #expect(fallback.header?.subtitle == "Aurora Fields")
        #expect(fallback.header?.artwork == .track(id: "t1"))
    }

    @Test
    func `album detail without songs has no header`() {
        let content = CarPlayContentBuilder.albumDetail(album: nil, albumID: "alb", tracks: [], limits: roomyLimits)

        #expect(content.header == nil)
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
        #expect(content.sections.map(\.style) == [.list, .list])
        #expect(content.header == nil)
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
    func `playlists show as tiles`() {
        let content = CarPlayContentBuilder.playlists([Playlist(name: "Road Trip")], limits: roomyLimits)

        #expect(content.sections.map(\.style) == [.tiles])
    }

    @Test
    func `playlist detail header carries the cover, song count and playback actions`() {
        let playlist = Playlist(name: "Road Trip", entries: [
            makeMockPlaylistEntry(trackID: "a", title: "A"),
            makeMockPlaylistEntry(trackID: "b", title: "B"),
        ])

        let content = CarPlayContentBuilder.playlistDetail(playlist, limits: roomyLimits)

        #expect(content.header?.title == "Road Trip")
        #expect(content.header?.subtitle == String(localized: "\(2) songs"))
        #expect(content.header?.detail == nil)
        #expect(content.header?.artwork == .playlist(id: playlist.id))
        #expect(content.header?.buttons.map(\.action) == [
            .playPlaylist(id: playlist.id, startEntryID: nil, shuffle: false),
            .playPlaylist(id: playlist.id, startEntryID: nil, shuffle: true),
        ])
        #expect(content.sections.map(\.style) == [.playbackActions, .list])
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
    func `playlist detail offers play and shuffle, and each song plays from its own entry`() {
        let playlist = Playlist(name: "Road Trip", entries: [
            makeMockPlaylistEntry(trackID: "a", title: "A"),
            makeMockPlaylistEntry(trackID: "b", title: "B"),
            makeMockPlaylistEntry(trackID: "a", title: "A"),
        ])

        let content = CarPlayContentBuilder.playlistDetail(playlist, limits: roomyLimits)

        #expect(content.title == "Road Trip")
        #expect(content.sections[0].rows[0].action == .playPlaylist(id: playlist.id, startEntryID: nil, shuffle: false))
        #expect(content.sections[0].rows[1].action == .playPlaylist(id: playlist.id, startEntryID: nil, shuffle: true))
        let songs = content.sections[1].rows
        #expect(songs.map(\.title) == ["A", "B", "A"])
        let thirdEntryID = playlist.songs[2].entryID
        #expect(songs[2].action == .playPlaylist(id: playlist.id, startEntryID: thirdEntryID, shuffle: false))
        #expect(Set(songs.map(\.id)).count == 3)
    }

    @Test
    func `a playlist row still starts at its song after songs above it are removed`() {
        let entries = [
            makeMockPlaylistEntry(trackID: "a", title: "A"),
            makeMockPlaylistEntry(trackID: "b", title: "B"),
            makeMockPlaylistEntry(trackID: "c", title: "C"),
        ]
        let tappedEntryID = entries[2].entryID
        let edited = Array(entries.dropFirst())

        #expect(CarPlayContentBuilder.playlistStart(entryID: tappedEntryID, in: edited) == .entry(index: 1))
        #expect(CarPlayContentBuilder.playlistStart(entryID: nil, in: edited) == .beginning)
    }

    @Test
    func `a playlist row whose song was removed plays nothing`() {
        let entries = [
            makeMockPlaylistEntry(trackID: "a", title: "A"),
            makeMockPlaylistEntry(trackID: "a", title: "A"),
        ]
        let removedEntryID = entries[1].entryID

        let start = CarPlayContentBuilder.playlistStart(entryID: removedEntryID, in: [entries[0]])

        #expect(start == .removed)
    }

    // MARK: - Up Next

    @Test
    func `up next starts at the playing song`() {
        let queue = ["q0", "q1", "q2", "q3"].map { PlaybackTrack(id: $0, title: $0.uppercased(), artistName: "Artist") }

        let content = CarPlayContentBuilder.upNext(queue: queue, playerIndex: 1, limits: roomyLimits)

        #expect(content.rows.map(\.title) == ["Q1", "Q2", "Q3"])
        #expect(content.rows.map(\.action) == [
            .skipToQueueTrack(trackID: "q1", queueIndex: 1),
            .skipToQueueTrack(trackID: "q2", queueIndex: 2),
            .skipToQueueTrack(trackID: "q3", queueIndex: 3),
        ])
        #expect(content.rows[0].trackID == "q1")
    }

    @Test
    func `a queue row keeps its position while the queue is unchanged`() {
        let queue = makeQueue(["q0", "q1", "q2", "q1"])

        let index = CarPlayContentBuilder.queueIndex(of: "q1", near: 3, in: queue, playerIndex: 1)

        #expect(index == 3)
    }

    @Test
    func `a queue row follows its song after the queue moves`() {
        let queue = makeQueue(["q0", "q1", "q2", "q3"])

        // Built while "q3" was at 2; a song was inserted ahead of it since.
        let moved = CarPlayContentBuilder.queueIndex(of: "q3", near: 2, in: queue, playerIndex: 1)
        // A repeated song picks the copy nearest the tapped row.
        let repeated = CarPlayContentBuilder.queueIndex(
            of: "q1",
            near: 5,
            in: makeQueue(["q0", "q1", "q2", "q3", "q4", "q9", "q1"]),
            playerIndex: 1,
        )

        #expect(moved == 3)
        #expect(repeated == 6)
    }

    @Test
    func `a queue row whose song left the list skips nowhere`() {
        let queue = makeQueue(["q0", "q1", "q2"])

        let removed = CarPlayContentBuilder.queueIndex(of: "q9", near: 2, in: queue, playerIndex: 1)
        // Songs before the playing one are not listed, so they do not count.
        let alreadyPlayed = CarPlayContentBuilder.queueIndex(of: "q0", near: 2, in: queue, playerIndex: 1)

        #expect(removed == nil)
        #expect(alreadyPlayed == nil)
    }

    @Test
    func `up next is empty when nothing is playing`() {
        let queue = [PlaybackTrack(id: "q0", title: "Q0", artistName: "Artist")]

        let content = CarPlayContentBuilder.upNext(queue: queue, playerIndex: nil, limits: roomyLimits)

        #expect(content.isEmpty)
        #expect(content.emptyTitle == String(localized: "Queue is Empty"))
    }

    // MARK: - Now Playing

    @Test
    func `now playing shows the playing song, then the songs after it`() {
        let queue = [
            PlaybackTrack(id: "q0", title: "Earlier", artistName: "Artist"),
            PlaybackTrack(id: "q1", title: "Glass Horizon", artistName: "Aurora Fields", albumName: "Northern Lines"),
            PlaybackTrack(id: "q2", title: "Neon Exit", artistName: "Cobalt Avenue", albumName: "Night Drive"),
            PlaybackTrack(id: "q3", title: "Tail Lights", artistName: "Cobalt Avenue"),
        ]

        let content = CarPlayContentBuilder.nowPlaying(queue: queue, playerIndex: 1, libraryAlbumID: nil, limits: roomyLimits)

        #expect(content.sections.map(\.style) == [.currentSong, .list])
        #expect(content.sections.allSatisfy { $0.header == nil })
        let current = content.sections[0].rows
        #expect(current.map(\.title) == ["Glass Horizon"])
        #expect(current[0].detail == ["Aurora Fields", "Northern Lines"].joinedForDisplay)
        #expect(current[0].action == .showNowPlaying)
        #expect(current[0].trackID == "q1")
        let upcoming = content.sections[1].rows
        #expect(upcoming.map(\.title) == ["Neon Exit", "Tail Lights"])
        #expect(upcoming.map(\.action) == [
            .skipToQueueTrack(trackID: "q2", queueIndex: 2),
            .skipToQueueTrack(trackID: "q3", queueIndex: 3),
        ])
        #expect(upcoming.map(\.trackID) == ["q2", "q3"])
    }

    @Test
    func `now playing header carries the playing song and opens the player`() {
        let artworkURL = URL(fileURLWithPath: "/tmp/artwork/q1.jpg")
        let queue = [
            PlaybackTrack(id: "q0", title: "Earlier", artistName: "Artist"),
            PlaybackTrack(
                id: "q1",
                title: "Glass Horizon",
                artistName: "Aurora Fields",
                albumName: "Northern Lines",
                albumID: "northern",
                artworkURL: artworkURL,
            ),
        ]

        let content = CarPlayContentBuilder.nowPlaying(queue: queue, playerIndex: 1, libraryAlbumID: "northern", limits: roomyLimits)
        let header = content.header

        #expect(header?.title == "Glass Horizon")
        #expect(header?.subtitle == "Aurora Fields")
        #expect(header?.detail == "Northern Lines")
        #expect(header?.artwork == .url(artworkURL))
        #expect(header?.buttons.map(\.title) == [String(localized: "Now Playing"), String(localized: "Open Album")])
        #expect(header?.buttons.map(\.action) == [.showNowPlaying, .openAlbum(albumID: "northern")])
    }

    @Test
    func `now playing offers no album for a song outside the library`() {
        let queue = [PlaybackTrack(id: "remote", title: "Remote Song", artistName: "Artist")]

        let content = CarPlayContentBuilder.nowPlaying(queue: queue, playerIndex: 0, libraryAlbumID: nil, limits: roomyLimits)

        #expect(content.header?.buttons.map(\.action) == [.showNowPlaying])
        #expect(content.header?.detail == nil)
        #expect(content.header?.artwork == .track(id: "remote"))
        // The last song in the queue has nothing after it.
        #expect(content.sections.map(\.style) == [.currentSong])
    }

    @Test
    func `now playing says nothing is playing without a current song`() {
        let queue = makeQueue(["q0", "q1"])

        for playerIndex in [nil, 5] as [Int?] {
            let content = CarPlayContentBuilder.nowPlaying(queue: queue, playerIndex: playerIndex, libraryAlbumID: "a", limits: roomyLimits)

            #expect(content.isEmpty)
            #expect(content.header == nil)
            #expect(content.emptyTitle == String(localized: "Nothing Playing"))
            #expect(content.emptySubtitle == nil)
        }
        let emptyQueue = CarPlayContentBuilder.nowPlaying(queue: [], playerIndex: 0, libraryAlbumID: nil, limits: roomyLimits)
        #expect(emptyQueue.isEmpty)
    }

    @Test
    func `now playing stops at the car's item limit`() {
        let queue = makeQueue((0 ..< 30).map { "q\($0)" })
        let limits = CarPlayListLimits(maximumItemCount: 6, maximumSectionCount: 10)

        let content = CarPlayContentBuilder.nowPlaying(queue: queue, playerIndex: 3, libraryAlbumID: nil, limits: limits)

        #expect(content.rows.count == 6)
        #expect(content.sections[0].rows.map(\.trackID) == ["q3"])
        #expect(content.sections[1].rows.map(\.trackID) == ["q4", "q5", "q6", "q7", "q8"])
        #expect(Set(content.rows.map(\.id)).count == content.rows.count)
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
            CarPlaySection(rows: [CarPlayRow(id: "\(index)", title: "\(index)", action: .openAlbum(albumID: "\(index)"))])
        }

        let fitted = CarPlayContentBuilder.fitted(sections, to: CarPlayListLimits(maximumItemCount: 100, maximumSectionCount: 2))

        #expect(fitted.count == 2)
        #expect(fitted.flatMap(\.rows).map(\.title) == ["0", "1"])
    }

    @Test
    func `sections left without rows are dropped`() {
        let sections = [
            CarPlaySection(header: "Empty", rows: []),
            CarPlaySection(rows: [CarPlayRow(id: "a", title: "A", action: .openAlbum(albumID: "a"))]),
            CarPlaySection(rows: [CarPlayRow(id: "b", title: "B", action: .openAlbum(albumID: "b"))]),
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

    private func makeQueue(_ ids: [String]) -> [PlaybackTrack] {
        ids.map { PlaybackTrack(id: $0, title: $0.uppercased(), artistName: "Artist") }
    }

    private func makeAlbum(
        _ id: String,
        title: String,
        artist: String = "Artist",
        artworkTrackID: String? = nil,
    ) -> AlbumGroup {
        AlbumGroup(
            albumID: id,
            albumTitle: title,
            artistName: artist,
            trackCount: 1,
            artworkTrackID: artworkTrackID,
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
