import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ServerSearchServiceTests {
    @Test
    func `Chinese queries are sent in both scripts, the typed form first`() {
        #expect(ServerSearchService.forms(for: searchQuery("爱情")) == ["爱情", "愛情"])
        #expect(ServerSearchService.forms(for: searchQuery("愛情")) == ["愛情", "爱情"])
        #expect(ServerSearchService.forms(for: searchQuery("Love Song")) == ["Love Song"])
    }

    @Test
    func `one request per form carries songs, albums and artists`() async throws {
        let client = FakeSearchCatalogClient()
        _ = try await ServerSearchService(client: client).firstPage(for: searchQuery("爱情"))
        let calls = client.calls
        #expect(Set(calls.map(\.query)) == ["爱情", "愛情"])
        for call in calls {
            #expect(call.songs == SearchPageRequest(limit: 25))
            #expect(call.albums == SearchPageRequest(limit: 25))
            #expect(call.artists == SearchPageRequest(limit: 25))
        }
    }

    @Test
    func `kinds left out are not asked for`() async throws {
        let client = FakeSearchCatalogClient()
        _ = try await ServerSearchService(client: client, kinds: [.songs, .albums]).firstPage(for: searchQuery("love"))
        #expect(client.calls.map(\.artists) == [.none])
    }

    @Test
    func `answers merge by ID with the typed form first, each in server order`() async throws {
        let client = FakeSearchCatalogClient { call in
            if call.query == "爱情" {
                // The typed form answers last; its order still wins.
                try await Task.sleep(for: .milliseconds(50))
                return ServerSearchResults(songs: [catalogSong("a", title: "A"), catalogSong("b", title: "B")])
            }
            return ServerSearchResults(songs: [catalogSong("c", title: "C"), catalogSong("b", title: "B")])
        }
        let page = try await ServerSearchService(client: client).firstPage(for: searchQuery("爱情"))
        #expect(page.results.songs.map(\.id) == ["a", "b", "c"])
    }

    @Test
    func `one form failing is not an error while another answers`() async throws {
        let client = FakeSearchCatalogClient { call in
            guard call.query == "愛情" else {
                throw FakeSearchCatalogClient.Failure()
            }
            return ServerSearchResults(albums: [catalogAlbum("x", title: "X")])
        }
        let page = try await ServerSearchService(client: client).firstPage(for: searchQuery("爱情"))
        #expect(page.results.albums.map(\.id) == ["x"])
        // The failed form is asked again for the next page.
        #expect(page.hasMore(.albums))
    }

    @Test
    func `every form failing throws`() async {
        let client = FakeSearchCatalogClient { _ in throw FakeSearchCatalogClient.Failure() }
        await #expect(throws: FakeSearchCatalogClient.Failure.self) {
            try await ServerSearchService(client: client).firstPage(for: searchQuery("爱情"))
        }
    }

    @Test
    func `each form pages on its own until it runs out`() async throws {
        let client = FakeSearchCatalogClient { call in
            if call.query == "爱情" {
                let start = call.songs.offset
                let count = call.songs.limit == 0 ? 0 : (start == 0 ? 25 : 4)
                return ServerSearchResults(songs: (0 ..< count).map { catalogSong("s\(start + $0)", title: "S") })
            }
            return ServerSearchResults(songs: call.songs.limit == 0 ? [] : [catalogSong("t0", title: "T")])
        }
        let service = ServerSearchService(client: client)
        let first = try await service.firstPage(for: searchQuery("爱情"))
        #expect(first.results.songs.count == 26)
        #expect(first.hasMore(.songs))
        #expect(!first.hasMore(.albums))

        let second = try await service.nextPage(after: first, kind: .songs)
        #expect(second.results.songs.count == 30)
        #expect(!second.hasMore(.songs))
        let pageCalls = client.calls.dropFirst(2)
        #expect(pageCalls.map(\.query) == ["爱情"])
        #expect(pageCalls.first?.songs == SearchPageRequest(limit: 25, offset: 25))
        #expect(pageCalls.first?.albums == SearchPageRequest.none)
        #expect(second.added(since: first).songs.map(\.id) == ["s25", "s26", "s27", "s28"])

        let third = try await service.nextPage(after: second, kind: .songs)
        #expect(third == second)
        #expect(client.calls.count == 3)
    }

    @Test
    func `stored matches are ranked by the local rules`() {
        let stored = ServerSearchResults(songs: [
            catalogSong("1", title: "Kebab Shop"),
            catalogSong("2", title: "Abba Gold"),
            catalogSong("3", title: "Ab"),
        ])
        let ranked = ServerSearchService.rankStored(stored, query: searchQuery("ab"))
        // A short term matches only at the start of a word.
        #expect(ranked.songs.map(\.id) == ["3", "2"])
    }

    @Test
    func `the catalog search text folds like the engine`() {
        let fold = SearchCatalogText.folding.fold
        #expect(fold("後來的我們") == fold("后来的我们"))
        #expect(SearchCatalogText.terms(for: searchQuery("ＬＯＶＥ  後來")) == [fold("love"), fold("后来")])
    }
}
