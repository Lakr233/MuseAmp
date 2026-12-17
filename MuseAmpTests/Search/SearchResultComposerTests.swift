import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing

struct SearchResultComposerTests {
    private let query = searchQuery("rain")

    private func songRows(_ ids: [String]) -> [SearchRow] {
        ids.map { .song(LibrarySearchEngine.songHit(searchTrack($0, title: "Rain \($0)"), query: query, isFuzzy: false)) }
    }

    @Test
    func `a scope's answer shown in All is cut to All's caps until All answers`() {
        let local = LocalSearchResults(
            sections: [SearchResultSection(kind: .songs, rows: songRows((1 ... 8).map { "t\($0)" }), canShowAll: false)],
            indexState: .ready,
            isFuzzy: false,
        )
        let adapted = SearchResultComposer.adapting(local, to: .all)
        #expect(adapted.sections.first?.rows.count == 5)
        #expect(adapted.sections.first?.canShowAll == true)

        let albumsOnly = SearchResultComposer.adapting(local, to: .albums)
        #expect(albumsOnly.sections.isEmpty)
    }

    @Test
    func `promoted local copies fill their section up to the cap`() {
        let local = LocalSearchResults(
            sections: [SearchResultSection(kind: .songs, rows: songRows(["t1", "t2", "t3", "t4"]), canShowAll: false)],
            indexState: .ready,
            isFuzzy: false,
            songTrackIDs: ["t1", "t2", "t3", "t4"],
        )
        let composition = SearchComposition(
            query: query,
            scope: .all,
            local: local,
            server: ServerReconciliation(
                results: ServerSearchResults(),
                localTracks: [searchTrack("t2", title: "Rain t2"), searchTrack("d1", title: "Unknown"), searchTrack("d2", title: "Other")],
            ),
        )
        let sections = SearchResultComposer.sections(for: composition)
        #expect(sections.first?.rows.map(\.id) == [.song("t1"), .song("t2"), .song("t3"), .song("t4"), .song("d1")])
        #expect(sections.first?.canShowAll == true)
    }

    @Test
    func `a promoted album without a local section gets one before the server sections`() {
        let album = AlbumGroup(albumID: "a1", albumTitle: "Unknown Album", artistName: "X", trackCount: 3, totalDurationSeconds: 600)
        let composition = SearchComposition(
            query: query,
            scope: .all,
            local: LocalSearchResults(
                sections: [SearchResultSection(kind: .songs, rows: songRows(["t1"]), canShowAll: false)],
                indexState: .ready,
                isFuzzy: false,
                songTrackIDs: ["t1"],
            ),
            server: ServerReconciliation(
                results: ServerSearchResults(songs: [catalogSong("s1", title: "Rain Song")]),
                localAlbums: [album],
            ),
        )
        let sections = SearchResultComposer.sections(for: composition)
        #expect(sections.map(\.kind) == [.songs, .albums, .serverSongs])
    }

    @Test
    func `server rows in All show their cap and offer more while the server may have more`() {
        let songs = (0 ..< 3).map { catalogSong("s\($0)", title: "Rain \($0)") }
        let base = SearchComposition(
            query: query,
            scope: .all,
            local: .empty,
            server: ServerReconciliation(results: ServerSearchResults(songs: songs, artists: [catalogArtist("ar", name: "Rain Man")])),
        )
        let closed = SearchResultComposer.sections(for: base)
        #expect(closed.map(\.kind) == [.serverSongs, .serverArtists])
        #expect(closed.first?.canShowAll == false)

        var open = base
        open.serverHasMore = [.songs]
        #expect(SearchResultComposer.sections(for: open).first?.canShowAll == true)
    }

    @Test
    func `a server artist keeps its ID, cover ID and album count`() throws {
        let artist = CatalogArtist(
            id: "ar-1",
            attributes: CatalogArtistAttributes(name: "Rain Man", artwork: Artwork(width: nil, height: nil, url: nil, coverArtID: "ar-1-cover"), albumCount: 4),
        )
        let composition = SearchComposition(
            query: query,
            scope: .artists,
            local: .empty,
            server: ServerReconciliation(results: ServerSearchResults(artists: [artist])),
        )
        let section = try #require(SearchResultComposer.sections(for: composition).first)
        #expect(section.kind == .serverArtists)
        guard case let .serverArtist(hit) = section.rows.first else {
            Issue.record("expected a server artist row")
            return
        }
        #expect(hit.artist.serverID == "ar-1")
        #expect(hit.artist.key == ArtistIdentity.key(for: "Rain Man"))
        #expect(hit.artwork?.coverArtID == "ar-1-cover")
        #expect(hit.albumCount == 4)
    }

    @Test
    func `a row listed twice keeps its first place`() {
        let sections = SearchResultComposer.withUniqueRows([
            SearchResultSection(kind: .songs, rows: songRows(["t1", "t2"]), canShowAll: false),
            SearchResultSection(kind: .songs, rows: songRows(["t2"]), canShowAll: false),
        ])
        #expect(sections.count == 1)
        #expect(sections.first?.rows.map(\.id) == [.song("t1"), .song("t2")])
    }
}
