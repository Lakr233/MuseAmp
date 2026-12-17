import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing

@Suite(.timeLimit(.minutes(3)))
struct LibrarySearchEngineTests {
    // MARK: Fields

    @Test
    func `title, artist and album each find a song`() async throws {
        let source = FakeLibrarySearchSource(tracks: [
            searchTrack("t1", title: "Northern Lights", artist: "Aurora Band", album: "Winter Record"),
            searchTrack("t2", title: "Something Else", artist: "Other", album: "Other Album"),
        ])
        let engine = await makeReadyEngine(source)

        for text in ["northern", "aurora", "winter record"] {
            let results = try await engine.search(searchQuery(text), scope: .all)
            #expect(results.rowIDs(.songs) == [.song("t1")], "query \(text)")
        }
    }

    @Test
    func `albums match by title and artist and playlists by name or a song inside`() async throws {
        let playlist = Playlist(
            name: "Road Trip",
            entries: [PlaylistEntry(trackID: "x", title: "Highway Song", artistName: "Driver")],
        )
        let source = FakeLibrarySearchSource(
            tracks: [searchTrack("t1", title: "One", artist: "Blue Band", album: "Blue Album")],
            playlists: [playlist],
        )
        let engine = await makeReadyEngine(source)

        let albums = try await engine.search(searchQuery("blue album"), scope: .all)
        #expect(albums.rowIDs(.albums) == [.album("album-Blue Album")])

        let byName = try await engine.search(searchQuery("road trip"), scope: .all)
        #expect(byName.rowIDs(.playlists) == [.playlist(playlist.id)])
        if case let .playlist(hit) = byName.section(.playlists)?.rows.first {
            #expect(hit.matchedSong == nil)
            #expect(!hit.name.ranges.isEmpty)
        }

        let bySong = try await engine.search(searchQuery("highway"), scope: .all)
        guard case let .playlist(hit) = bySong.section(.playlists)?.rows.first else {
            Issue.record("expected a playlist row")
            return
        }
        #expect(hit.matchedSong?.text == "Highway Song")
        #expect(hit.name.ranges.isEmpty)
    }

    @Test
    func `Simplified and Traditional Chinese find each other and are highlighted`() async throws {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "後來", artist: "劉若英")])
        let engine = await makeReadyEngine(source)

        let results = try await engine.search(searchQuery("后来"), scope: .all)
        guard case let .song(hit) = results.section(.songs)?.rows.first else {
            Issue.record("expected a song row")
            return
        }
        #expect(hit.title.text == "後來")
        #expect(hit.title.ranges == [NSRange(location: 0, length: 2)])
    }

    // MARK: Bands and order

    @Test
    func `sections follow their best band, ties in the fixed order`() async throws {
        let source = FakeLibrarySearchSource(tracks: [
            // "jay" is the whole album title (band 3) but only a song's artist (band 2).
            searchTrack("t1", title: "Track", artist: "Jay", album: "Jay"),
        ])
        let engine = await makeReadyEngine(source)
        let jay = try await engine.search(searchQuery("jay"), scope: .all)
        #expect(jay.kinds == [.albums, .songs])

        let other = FakeLibrarySearchSource(tracks: [
            searchTrack("t1", title: "Moon River", artist: "A", album: "Blue Moon"),
        ])
        let engine2 = await makeReadyEngine(other)
        // Song title starts with the query (band 3), album only has it later (band 2).
        let moon = try await engine2.search(searchQuery("moon"), scope: .all)
        #expect(moon.kinds == [.songs, .albums])

        let tie = FakeLibrarySearchSource(tracks: [
            searchTrack("t1", title: "Echo", artist: "A", album: "Echo"),
        ])
        let engine3 = await makeReadyEngine(tie)
        let echo = try await engine3.search(searchQuery("echo"), scope: .all)
        #expect(echo.kinds == [.songs, .albums])
    }

    @Test
    func `inside a section band, then quality, then title decide`() async throws {
        let source = FakeLibrarySearchSource(tracks: [
            searchTrack("t1", title: "Love Story", artist: "A"),
            searchTrack("t2", title: "Endless Love", artist: "B"),
            searchTrack("t3", title: "Love", artist: "C"),
            searchTrack("t4", title: "Track", artist: "Love Club"),
        ])
        let engine = await makeReadyEngine(source)
        let results = try await engine.search(searchQuery("love"), scope: .songs)
        // Band 3: whole title, then title prefix. Band 2: the artist's prefix
        // is a better quality than a later word of the title (3.6).
        #expect(results.rowIDs(.songs) == [.song("t3"), .song("t1"), .song("t4"), .song("t2")])
    }

    // MARK: Fuzzy gate

    /// Fewer than three exact hits open the fuzzy tier; its hits rank last.
    @Test(arguments: [2, 3])
    func `the fuzzy tier opens below three exact hits`(exactCount: Int) async throws {
        let exact = (1 ... exactCount).map { searchTrack("t\($0)", title: "Yesterday", artist: "A\($0)", album: "Album \($0)") }
        let typo = searchTrack("typo", title: "Yesterdey", artist: "C", album: "Three")
        let engine = await makeReadyEngine(FakeLibrarySearchSource(tracks: exact + [typo]))
        let results = try await engine.search(searchQuery("yesterday"), scope: .all)
        let opens = exactCount < 3
        #expect(results.isFuzzy == opens)
        #expect(results.rowIDs(.songs) == exact.map { .song($0.trackID) } + (opens ? [.song("typo")] : []))
    }

    @Test
    func `the fuzzy gate counts every section whatever the scope`() async throws {
        let source = FakeLibrarySearchSource(tracks: [
            searchTrack("t1", title: "Yesterday", artist: "A", album: "Yesterday"),
            searchTrack("t2", title: "Yesterday", artist: "B", album: "Two"),
            searchTrack("t3", title: "Yesterdey", artist: "C", album: "Three"),
        ])
        let engine = await makeReadyEngine(source)
        // Two songs and one album match exactly: three hits in all.
        let results = try await engine.search(searchQuery("yesterday"), scope: .songs)
        #expect(!results.isFuzzy)
        #expect(results.rowIDs(.songs) == [.song("t1"), .song("t2")])
        #expect(results.section(.albums) == nil)
    }

    // MARK: Short queries and lyrics

    @Test
    func `one or two letters match only at the start of a word and never lyrics`() async throws {
        let source = FakeLibrarySearchSource(
            tracks: [
                searchTrack("t1", title: "Abba Gold", artist: "A"),
                searchTrack("t2", title: "Kebab", artist: "B"),
            ],
            lyrics: ["t2": "[00:01.00]ab ab ab"],
        )
        let engine = await makeReadyEngine(source)
        let results = try await engine.search(searchQuery("ab"), scope: .all)
        #expect(results.rowIDs(.songs) == [.song("t1")])
        #expect(results.section(.lyrics) == nil)
    }

    @Test
    func `a lyrics hit shows its line with the time it is sung`() async throws {
        let source = FakeLibrarySearchSource(
            tracks: [searchTrack("t1", title: "Song", artist: "A")],
            lyrics: ["t1": "[00:01.00]first line\n[00:05.50]wind of change blows\n[00:09.00]third line"],
        )
        let engine = await makeReadyEngine(source)
        let results = try await engine.search(searchQuery("wind of change"), scope: .all)
        guard case let .lyrics(hit) = results.section(.lyrics)?.rows.first else {
            Issue.record("expected a lyrics row")
            return
        }
        #expect(hit.best.startTime == 5.5)
        #expect(hit.best.lines.first?.text.text == "wind of change blows")
        #expect(hit.best.lines.first?.text.ranges == [NSRange(location: 0, length: 14)])
        #expect(hit.others.isEmpty)
    }

    @Test
    func `the Lyrics scope lists other passages of a song once each`() async throws {
        let lyrics = """
        [00:01.00]hold on tight
        [00:02.00]something
        [00:03.00]hold on tight
        [00:04.00]else
        [00:05.00]hold on to me
        """
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "Song", artist: "A")], lyrics: ["t1": lyrics])
        let engine = await makeReadyEngine(source)

        let all = try await engine.search(searchQuery("hold on"), scope: .all)
        guard case let .lyrics(allHit) = all.section(.lyrics)?.rows.first else {
            Issue.record("expected a lyrics row")
            return
        }
        #expect(allHit.others.isEmpty)

        let scoped = try await engine.search(searchQuery("hold on"), scope: .lyrics)
        guard case let .lyrics(hit) = scoped.section(.lyrics)?.rows.first else {
            Issue.record("expected a lyrics row")
            return
        }
        // The repeated chorus counts once, and no two passages start on the
        // same line (their rows would share an identifier).
        let passages = [hit.best] + hit.others
        let firstLines = passages.map { $0.lines.first(where: \.isMatch)?.text.text }
        #expect(firstLines.count(where: { $0 == "hold on tight" }) == 1)
        #expect(firstLines.contains("hold on to me"))
        #expect(Set(passages.map(\.index)).count == passages.count)
    }

    @Test
    func `a song titled as the query leads the lyrics matches, the rest keep their order`() async throws {
        let source = FakeLibrarySearchSource(
            tracks: [
                searchTrack("t1", title: "晚风", artist: "A"),
                searchTrack("t2", title: "早安", artist: "B"),
                searchTrack("t3", title: "长街", artist: "C"),
                searchTrack("t4", title: "你好", artist: "D"),
            ],
            lyrics: [
                "t1": "[00:01.00]你好吗 我的老朋友",
                "t2": "[00:01.00]你好 早晨的阳光",
                "t3": "[00:01.00]最后才说一声你好",
                "t4": "[00:01.00]我想轻轻对你说你好",
            ],
        )
        let engine = await makeReadyEngine(source)

        // A match at the start of a line ranks first, so by its lyrics
        // alone the song named 你好 would miss All's three rows.
        let all = try await engine.search(searchQuery("你好"), scope: .all)
        #expect(all.kinds.first == .songs)
        #expect(all.rowIDs(.songs) == [.song("t4")])
        #expect(all.rowIDs(.lyrics).count == 3)
        #expect(all.rowIDs(.lyrics).first == .lyrics("t4"))

        let scoped = try await engine.search(searchQuery("你好"), scope: .lyrics)
        let ids = scoped.rowIDs(.lyrics)
        #expect(ids.count == 4)
        #expect(ids.first == .lyrics("t4"))
        #expect(Set(ids.dropFirst().prefix(2)) == [.lyrics("t1"), .lyrics("t2")])
        #expect(ids.last == .lyrics("t3"))
    }

    @Test
    func `exact titles move first and both parts keep their order`() {
        let ranked = ["b", "x1", "a", "x2", "c"]
        #expect(LibrarySearchEngine.exactTitlesFirst(ranked) { $0.hasPrefix("x") } == ["x1", "x2", "b", "a", "c"])
        #expect(LibrarySearchEngine.exactTitlesFirst(ranked) { _ in false } == ranked)
    }

    // MARK: Caps

    @Test
    func `All shows five songs and offers the rest, the scope lists them all`() async throws {
        let tracks = (1 ... 7).map { searchTrack("t\($0)", title: "Rain \($0)", artist: "A", album: "Album \($0)") }
        let engine = await makeReadyEngine(FakeLibrarySearchSource(tracks: tracks))

        let all = try await engine.search(searchQuery("rain"), scope: .all)
        #expect(all.section(.songs)?.rows.count == 5)
        #expect(all.section(.songs)?.canShowAll == true)
        #expect(all.songTrackIDs.count == 7)

        let songs = try await engine.search(searchQuery("rain"), scope: .songs)
        #expect(songs.section(.songs)?.rows.count == 7)
        #expect(songs.section(.songs)?.canShowAll == false)
        #expect(songs.kinds == [.songs])
    }

    @Test
    func `All shows three albums and three lyrics songs`() async throws {
        let tracks = (1 ... 4).map { searchTrack("t\($0)", title: "T\($0)", artist: "A", album: "Storm \($0)") }
        let lyrics = Dictionary(uniqueKeysWithValues: (1 ... 4).map { ("t\($0)", "[00:01.00]storm is coming") })
        let engine = await makeReadyEngine(FakeLibrarySearchSource(tracks: tracks, lyrics: lyrics))

        let all = try await engine.search(searchQuery("storm"), scope: .all)
        #expect(all.section(.albums)?.rows.count == 3)
        #expect(all.section(.albums)?.canShowAll == true)
        #expect(all.section(.lyrics)?.rows.count == 3)
        #expect(all.section(.lyrics)?.canShowAll == true)
    }

    // MARK: Artists

    @Test
    func `artists come from the library's artist rows, performers only`() async throws {
        let source = FakeLibrarySearchSource(
            tracks: [searchTrack("t1", title: "Duet", artist: "Alpha & Beta", album: "Duets")],
            artists: [
                libraryArtist("Alpha", albums: 2, songs: 5, artworkTrackID: "t1"),
                libraryArtist("Alpha Guest", isListed: false, albums: 0, songs: 0, guestSongs: 2),
                libraryArtist("Alpha Hits", kind: .compilation, albums: 1, songs: 0),
                libraryArtist("", kind: .unknown, albums: 0, songs: 4),
            ],
        )
        let engine = await makeReadyEngine(source)

        let alpha = try await engine.search(searchQuery("alpha"), scope: .artists)
        let hits = alpha.section(.artists)?.rows.compactMap { row -> ArtistSearchHit? in
            guard case let .artist(hit) = row else { return nil }
            return hit
        } ?? []
        // The compilation label and the unknown artist are left out; a guest
        // is found although the Artists list does not list it.
        #expect(hits.map(\.artist.name) == ["Alpha", "Alpha Guest"])
        #expect(hits.first?.artist.key == ArtistIdentity.key(for: "Alpha"))
        #expect(hits.first?.albumCount == 2)
        #expect(hits.first?.songCount == 5)
        #expect(hits.first?.artworkTrackID == "t1")
        // A guest counts the songs it appears on.
        #expect(hits.last?.albumCount == 0)
        #expect(hits.last?.songCount == 2)

        let all = try await engine.search(searchQuery("alpha"), scope: .all)
        #expect(all.section(.artists)?.rows.count == 2)
    }

    @Test
    func `a track change reads the artists again`() async throws {
        let source = FakeLibrarySearchSource(
            tracks: [searchTrack("t1", title: "One", artist: "Gamma")],
            artists: [libraryArtist("Gamma")],
        )
        let engine = await makeReadyEngine(source)
        #expect(try await engine.search(searchQuery("delta"), scope: .artists).section(.artists) == nil)

        source.upsert(searchTrack("t2", title: "Two", artist: "Delta"))
        source.setArtists([libraryArtist("Gamma"), libraryArtist("Delta")])
        let readsBefore = source.artistReads
        engine.handle(LibraryChange(insertedTrackIDs: ["t2"], albumIDs: ["album-t2"]))
        let found = await eventually {
            await (try? engine.search(searchQuery("delta"), scope: .artists).section(.artists)?.rows.count) == 1
        }
        #expect(found)
        #expect(source.artistReads == readsBefore + 1)

        // A recomputed artist row alone (a new cover) is read again too.
        source.setArtists([libraryArtist("Gamma", artworkTrackID: "t1"), libraryArtist("Delta")])
        engine.handle(LibraryChange(artistKeys: [ArtistIdentity.key(for: "Gamma")]))
        let recovered = await eventually {
            guard case let .artist(hit)? = try? await engine.search(searchQuery("gamma"), scope: .artists)
                .section(.artists)?.rows.first
            else { return false }
            return hit.artworkTrackID == "t1"
        }
        #expect(recovered)
    }

    @Test
    func `a server artist the library has is left out`() async {
        let source = FakeLibrarySearchSource(
            tracks: [searchTrack("t1", title: "One", artist: "Epsilon")],
            artists: [libraryArtist("Epsilon")],
        )
        let engine = await makeReadyEngine(source)
        let server = ServerSearchResults(artists: [
            CatalogArtist(id: "ar-1", attributes: CatalogArtistAttributes(name: "EPSILON")),
            CatalogArtist(id: "ar-2", attributes: CatalogArtistAttributes(name: "Zeta")),
        ])
        let reconciled = await engine.reconcile(server)
        #expect(reconciled.results.artists.map(\.id) == ["ar-2"])
    }

    // MARK: Cancellation and empty states

    @Test
    func `a query before the first build waits for titles and answers`() async throws {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "Waiting Room", artist: "A")])
        let engine = LibrarySearchEngine(source: source)
        let results = try await engine.search(searchQuery("waiting"), scope: .all)
        #expect(results.rowIDs(.songs) == [.song("t1")])
        #expect(results.indexState != .empty)
    }

    @Test
    func `an unreadable library answers with nothing and builds again on the next prepare`() async throws {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "Later", artist: "A")])
        source.setFailsReads(true)
        let engine = LibrarySearchEngine(source: source)
        let first = try await engine.search(searchQuery("later"), scope: .all)
        #expect(first.sections.isEmpty)
        #expect(first.indexState == .empty)

        source.setFailsReads(false)
        await engine.prepare()
        await waitUntil(engine, is: .ready)
        let second = try await engine.search(searchQuery("later"), scope: .all)
        #expect(second.rowIDs(.songs) == [.song("t1")])
    }

    @Test
    func `a cancelled search throws instead of answering`() async throws {
        let tracks = (0 ..< 5000).map { searchTrack("t\($0)", title: "Song \($0)", artist: "A") }
        let engine = await makeReadyEngine(FakeLibrarySearchSource(tracks: tracks))
        let task = Task {
            try await engine.search(searchQuery("song"), scope: .songs)
        }
        task.cancel()
        let outcome = await task.result
        if case .success = outcome {
            // The search may finish before it sees the cancellation; that is
            // allowed, an old answer is dropped by the session.
            return
        }
        #expect(throws: CancellationError.self) { try outcome.get() }
    }
}
