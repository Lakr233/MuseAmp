import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

@Suite(.timeLimit(.minutes(3)))
struct LibrarySearchIndexUpdateTests {
    private func songIDs(_ engine: LibrarySearchEngine, _ text: String, scope: SearchScope = .songs) async -> [SearchRowID] {
        await (try? engine.search(searchQuery(text), scope: scope))?.rowIDs(.songs) ?? []
    }

    @Test
    func `an inserted track is found after its change arrives`() async {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "Old Song")])
        let engine = await makeReadyEngine(source)
        #expect(await songIDs(engine, "fresh").isEmpty)

        source.upsert(searchTrack("t2", title: "Fresh Song"))
        engine.handle(LibraryChange(insertedTrackIDs: ["t2"], albumIDs: ["album-Album t2"]))

        #expect(await eventually { await songIDs(engine, "fresh") == [.song("t2")] })
        #expect(source.fullReads == 1, "an insert re-reads that track only")
    }

    @Test
    func `an updated track is found by its new title only`() async {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "Draft Title")])
        let engine = await makeReadyEngine(source)

        source.upsert(searchTrack("t1", title: "Final Title"))
        engine.handle(LibraryChange(updatedTrackIDs: ["t1"]))

        #expect(await eventually { await songIDs(engine, "final") == [.song("t1")] })
        #expect(await songIDs(engine, "draft").isEmpty)
    }

    @Test
    func `a deleted track and its emptied album disappear`() async throws {
        let source = FakeLibrarySearchSource(tracks: [
            searchTrack("t1", title: "Keep", album: "Kept Album"),
            searchTrack("t2", title: "Gone", album: "Lost Album"),
        ])
        let engine = await makeReadyEngine(source)

        source.remove(trackID: "t2")
        engine.handle(LibraryChange(deletedTrackIDs: ["t2"], albumIDs: ["album-Lost Album"]))

        #expect(await eventually { await songIDs(engine, "gone").isEmpty })
        let albums = try await engine.search(searchQuery("lost album"), scope: .albums)
        #expect(albums.section(.albums) == nil)
        #expect(await songIDs(engine, "keep") == [.song("t1")])
    }

    @Test
    func `an album is refreshed even when the change names only its track`() async {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "One", album: "First Name", albumID: "a1")])
        let engine = await makeReadyEngine(source)

        source.upsert(searchTrack("t1", title: "One", album: "Second Name", albumID: "a1"))
        engine.handle(LibraryChange(updatedTrackIDs: ["t1"]))

        #expect(await eventually {
            let albums = try? await engine.search(searchQuery("second name"), scope: .albums)
            return albums?.rowIDs(.albums) == [.album("a1")]
        })
    }

    @Test
    func `a rebuild reads everything again and keeps answering meanwhile`() async {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "Before Rebuild")])
        let engine = await makeReadyEngine(source)

        source.setTracks([searchTrack("t9", title: "After Rebuild")])
        engine.handle(LibraryChange(isFullReload: true))

        #expect(await eventually { await songIDs(engine, "after") == [.song("t9")] })
        #expect(await songIDs(engine, "before").isEmpty)
        #expect(source.fullReads == 2)
    }

    @Test
    func `lyrics written during playback become searchable`() async throws {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "Quiet")])
        let engine = await makeReadyEngine(source)
        let before = try await engine.search(searchQuery("paper planes"), scope: .lyrics)
        #expect(before.section(.lyrics) == nil)

        source.setLyrics("[00:12.00]paper planes in the sky", for: "t1")
        engine.handle(LibraryChange(lyricsTrackIDs: ["t1"]))

        #expect(await eventually {
            let results = try? await engine.search(searchQuery("paper planes"), scope: .lyrics)
            return results?.rowIDs(.lyrics) == [.lyrics("t1")]
        })
    }

    @Test
    func `a search that read lyrics before they changed does not keep the old lines`() async throws {
        let source = FakeLibrarySearchSource(
            tracks: [searchTrack("t1", title: "Quiet")],
            lyrics: ["t1": "[00:01.00]rain on the old roof"],
        )
        let engine = await makeReadyEngine(source)
        // An older search reads the old lyrics and stops there.
        let gate = source.holdNextLyricsRead(of: "t1")
        let older = Task { try await engine.search(searchQuery("rain"), scope: .lyrics) }
        #expect(await eventually { gate.isHolding })

        source.setLyrics("[00:01.00]rain on the new roof", for: "t1")
        engine.handle(LibraryChange(lyricsTrackIDs: ["t1"]))
        #expect(await eventually { await lyricLines(engine, "new roof") == ["rain on the new roof"] })

        // It finishes after the change; later searches show the new lines.
        gate.open()
        _ = try await older.value
        #expect(await lyricLines(engine, "rain") == ["rain on the new roof"])
    }

    private func lyricLines(_ engine: LibrarySearchEngine, _ text: String) async -> [String] {
        let results = try? await engine.search(searchQuery(text), scope: .lyrics)
        return results?.section(.lyrics)?.rows.flatMap { row -> [String] in
            guard case let .lyrics(hit) = row else { return [] }
            return hit.best.lines.filter(\.isMatch).map(\.text.text)
        } ?? []
    }

    @Test
    func `a rebuild keeps lyrics searchable until the new lyrics are read`() async throws {
        let source = FakeLibrarySearchSource(
            tracks: [searchTrack("t1", title: "Quiet")],
            lyrics: ["t1": "[00:01.00]paper planes in the sky"],
        )
        let engine = await makeReadyEngine(source)
        // Shown once, so the row's lines are in memory and need no read.
        let before = try await engine.search(searchQuery("paper planes"), scope: .all)
        #expect(before.rowIDs(.lyrics) == [.lyrics("t1")])
        let gate = source.holdAllLyricsReads()
        engine.handle(LibraryChange(isFullReload: true))
        // The rebuild has read the titles again and waits on the lyrics.
        #expect(await eventually { gate.isHolding })

        let during = try await engine.search(searchQuery("paper planes"), scope: .all)
        gate.open()
        #expect(during.rowIDs(.lyrics) == [.lyrics("t1")])
        #expect(during.indexState == .ready)
    }

    @Test
    func `removed lyrics stop matching`() async {
        let source = FakeLibrarySearchSource(
            tracks: [searchTrack("t1", title: "Quiet")],
            lyrics: ["t1": "[00:12.00]paper planes in the sky"],
        )
        let engine = await makeReadyEngine(source)
        let before = try? await engine.search(searchQuery("paper planes"), scope: .lyrics)
        #expect(before?.rowIDs(.lyrics) == [.lyrics("t1")])

        source.setLyrics(nil, for: "t1")
        engine.handle(LibraryChange(lyricsTrackIDs: ["t1"]))

        #expect(await eventually {
            let results = try? await engine.search(searchQuery("paper planes"), scope: .lyrics)
            return results?.section(.lyrics) == nil
        })
    }

    @Test
    func `a re-ingested song keeps its lyrics`() async {
        let source = FakeLibrarySearchSource(
            tracks: [searchTrack("t1", title: "Quiet")],
            lyrics: ["t1": "[00:12.00]paper planes in the sky"],
        )
        let engine = await makeReadyEngine(source)

        source.upsert(searchTrack("t1", title: "Quiet Remaster"))
        engine.handle(LibraryChange(updatedTrackIDs: ["t1"]))

        #expect(await eventually { await songIDs(engine, "remaster") == [.song("t1")] })
        let results = try? await engine.search(searchQuery("paper planes"), scope: .lyrics)
        #expect(results?.rowIDs(.lyrics) == [.lyrics("t1")])
    }

    @Test
    func `playlist changes re-read the playlists`() async {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "One")])
        let engine = await makeReadyEngine(source)
        let playlist = Playlist(name: "Gym Mix")

        source.setPlaylists([playlist])
        engine.handle(LibraryChange(playlistIDs: [playlist.id]))

        #expect(await eventually {
            let results = try? await engine.search(searchQuery("gym"), scope: .playlists)
            return results?.rowIDs(.playlists) == [.playlist(playlist.id)]
        })
    }

    @Test
    func `changes before the first build are ignored and the build reads the latest library`() async {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "First")])
        let engine = LibrarySearchEngine(source: source)
        engine.handle(LibraryChange(insertedTrackIDs: ["t2"]))
        source.upsert(searchTrack("t2", title: "Second"))

        await engine.prepare()
        await waitUntil(engine, is: .ready)
        #expect(await songIDs(engine, "second") == [.song("t2")])
        #expect(source.fullReads == 1)
    }

    @Test
    func `the updates stream reports each new snapshot`() async {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "One")])
        let engine = LibrarySearchEngine(source: source)
        var iterator = engine.updates.makeAsyncIterator()
        await engine.prepare()
        #expect(await iterator.next() == .metadataReady)
        #expect(await iterator.next() == .ready)

        source.upsert(searchTrack("t2", title: "Two"))
        engine.handle(LibraryChange(insertedTrackIDs: ["t2"]))
        #expect(await iterator.next() == .ready)
    }

    @Test
    func `released memory is rebuilt by the next search`() async {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "Memory")])
        let engine = await makeReadyEngine(source)
        await engine.releaseMemory()
        #expect(await engine.indexState == .empty)
        #expect(await songIDs(engine, "memory") == [.song("t1")])
    }

    @Test
    func `an update that cannot read keeps the snapshot and rebuilds on prepare`() async {
        let source = FakeLibrarySearchSource(tracks: [searchTrack("t1", title: "Stable")])
        let engine = await makeReadyEngine(source)

        source.setFailsReads(true)
        engine.handle(LibraryChange(updatedTrackIDs: ["t1"]))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await songIDs(engine, "stable") == [.song("t1")])

        source.setFailsReads(false)
        source.upsert(searchTrack("t1", title: "Renamed"))
        await engine.prepare()
        #expect(await eventually { await songIDs(engine, "renamed") == [.song("t1")] })
        #expect(source.fullReads == 2)
    }

    @Test
    func `server duplicates are checked against the whole library`() async {
        let source = FakeLibrarySearchSource(tracks: [
            searchTrack("t1", title: "Same Song", artist: "Singer", duration: 200),
            searchTrack("t2", title: "Downloaded", artist: "Singer", album: "Unknown Album", albumID: "srv-album"),
        ])
        let engine = await makeReadyEngine(source)
        let reconciled = await engine.reconcile(ServerSearchResults(
            songs: [
                catalogSong("s1", title: "Same Song", artist: "Singer", durationMillis: 201_500),
                catalogSong("s2", title: "Same Song", artist: "Singer", durationMillis: 260_000),
                catalogSong("t2", title: "Downloaded", artist: "Singer"),
            ],
            albums: [catalogAlbum("srv-album", title: "Real Album Name", artist: "Singer", trackCount: 12)],
        ))
        // Within 2 seconds: same song. A minute longer: another version.
        #expect(reconciled.results.songs.map(\.id) == ["s2"])
        #expect(reconciled.localTracks.map(\.trackID) == ["t1", "t2"])
        // Same ID: the album page shows the missing tracks itself.
        #expect(reconciled.results.albums.isEmpty)
        #expect(reconciled.localAlbums.map(\.albumID) == ["srv-album"])
    }

    @Test
    func `a partly downloaded album with another ID stays on the server list`() async {
        let source = FakeLibrarySearchSource(tracks: [
            searchTrack("t1", title: "A", artist: "Band", album: "Big Album", albumID: "local-1"),
        ])
        let engine = await makeReadyEngine(source)
        let partial = await engine.reconcile(ServerSearchResults(
            albums: [catalogAlbum("srv-1", title: "Big Album", artist: "Band", trackCount: 12)],
        ))
        #expect(partial.results.albums.map(\.id) == ["srv-1"])

        let complete = await engine.reconcile(ServerSearchResults(
            albums: [catalogAlbum("srv-1", title: "Big Album", artist: "Band", trackCount: 1)],
        ))
        #expect(complete.results.albums.isEmpty)
        #expect(complete.localAlbums.map(\.albumID) == ["local-1"])
    }
}
