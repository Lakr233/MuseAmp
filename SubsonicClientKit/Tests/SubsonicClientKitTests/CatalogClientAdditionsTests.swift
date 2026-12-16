import Foundation
@testable import SubsonicClientKit
import Testing

/// Routes requests by host, so every test owns its server and the suites in
/// this target can run in parallel without seeing each other's replies.
private final class HostRoutedURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (statusCode: Int, body: Data)

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handlers: [String: Handler] = [:]

    static func makeService(handler: @escaping Handler, username: String = "demo") -> SubsonicMusicService {
        let host = "h\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).test"
        lock.withLock { handlers[host] = handler }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HostRoutedURLProtocol.self]
        return SubsonicMusicService(
            baseURL: URL(string: "https://\(host)/rest")!,
            username: username,
            password: "secret",
            session: URLSession(configuration: configuration),
        )
    }

    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let handler = Self.lock.withLock { request.url?.host.flatMap { Self.handlers[$0] } }
        guard let url = request.url, let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        do {
            let reply = try handler(request)
            let response = HTTPURLResponse(url: url, statusCode: reply.statusCode, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func increment(_ key: String) {
        lock.withLock { counts[key, default: 0] += 1 }
    }

    func value(_ key: String) -> Int {
        lock.withLock { counts[key, default: 0] }
    }
}

private enum Reply {
    static func ok(_ payload: [String: Any]) throws -> (statusCode: Int, body: Data) {
        let body: [String: Any] = [
            "subsonic-response": ["status": "ok", "version": "1.16.1", "openSubsonic": true]
                .merging(payload) { _, new in new },
        ]
        return try (200, JSONSerialization.data(withJSONObject: body))
    }

    static func failed(code: Int, message: String = "failure", statusCode: Int = 200) throws -> (statusCode: Int, body: Data) {
        let body: [String: Any] = [
            "subsonic-response": [
                "status": "failed",
                "version": "1.16.1",
                "error": ["code": code, "message": message],
            ],
        ]
        return try (statusCode, JSONSerialization.data(withJSONObject: body))
    }

    static func raw(_ text: String, statusCode: Int = 200) -> (statusCode: Int, body: Data) {
        (statusCode, Data(text.utf8))
    }

    static var openSubsonicAlbum: [String: Any] {
        [
            "album": [
                "id": "al-1",
                "name": "Days Gone By",
                "artist": "Jay Chou & Fei Yu-Ching",
                "artistId": "ar-1",
                "artists": [
                    ["id": "ar-1", "name": "Jay Chou"],
                    ["id": "ar-2", "name": "Fei Yu-Ching"],
                    ["id": "ar-2", "name": "Fei Yu-Ching"],
                    ["id": "ar-3"],
                    ["id": "", "name": "Guest Without ID"],
                ],
                "coverArt": "al-1_cover",
                "songCount": 2,
                "year": 2007,
                "genre": "Mandopop",
                "genres": [["name": "Mandopop"], ["name": "Ballad"]],
                "sortName": "days gone by",
                "song": [
                    [
                        "id": "so-1",
                        "title": "Shi Fen",
                        "album": "Days Gone By",
                        "albumId": "al-1",
                        "artist": "Jay Chou feat. Fei Yu-Ching",
                        "artistId": "ar-1",
                        "artists": [["id": "ar-1", "name": "Jay Chou"], ["id": "ar-2", "name": "Fei Yu-Ching"]],
                        "albumArtists": [["id": "ar-1", "name": "Jay Chou"]],
                        "coverArt": "so-1_cover",
                        "track": 1,
                        "duration": 200,
                    ],
                    [
                        "id": "so-2",
                        "title": "Second",
                        "albumId": "al-1",
                        "artist": "Jay Chou",
                        "artistId": "ar-1",
                        "track": 2,
                    ],
                ],
            ],
        ]
    }

    static var classicSong: [String: Any] {
        [
            "song": [
                "id": "so-9",
                "title": "Classic",
                "album": "Old Album",
                "albumId": "al-9",
                "artist": "Old Artist",
                "artistId": "ar-9",
                "coverArt": "al-9",
                "genre": "Rock",
            ],
        ]
    }

    static var artist: [String: Any] {
        [
            "artist": [
                "id": "ar-1",
                "name": "Jay Chou",
                "coverArt": "ar-1",
                "albumCount": 2,
                "sortName": "chou jay",
                "artistImageUrl": "https://images.example/jay.jpg",
                "album": [
                    ["id": "al-1", "name": "Days Gone By", "artist": "Jay Chou", "artistId": "ar-1", "coverArt": "al-1", "songCount": 10, "year": 2007],
                    ["id": "al-2", "name": "Fantasy", "artist": "Jay Chou", "artistId": "ar-1", "coverArt": "al-2", "songCount": 10, "year": 2001],
                ],
            ],
        ]
    }
}

private func queryItems(_ request: URLRequest) -> [String: String] {
    let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
}

private func caughtError(_ work: () async throws -> some Any) async -> APIError? {
    do {
        _ = try await work()
        return nil
    } catch {
        return error as? APIError
    }
}

struct CatalogClientAdditionsTests {
    // MARK: Cover IDs and OpenSubsonic artists

    @Test
    func `album keeps cover IDs and the OpenSubsonic artist lists`() async throws {
        let service = HostRoutedURLProtocol.makeService { _ in try Reply.ok(Reply.openSubsonicAlbum) }
        let album = try #require(try await service.album(id: "al-1").firstAlbum)

        #expect(album.attributes.artwork?.coverArtID == "al-1_cover")
        #expect(album.attributes.artwork?.url?.contains("getCoverArt.view") == true)
        #expect(album.attributes.sortName == "days gone by")
        #expect(album.attributes.genreNames == ["Mandopop", "Ballad"])
        let owners = album.relationships?.artists?.data ?? []
        // Repeated entries and entries without a name are dropped; a blank ID is kept as "".
        #expect(owners.map(\.attributes.name) == ["Jay Chou", "Fei Yu-Ching", "Guest Without ID"])
        #expect(owners.map(\.id) == ["ar-1", "ar-2", ""])
        #expect(owners.allSatisfy { $0.attributes.artwork?.coverArtID == nil })

        let tracks = album.relationships?.tracks?.data ?? []
        #expect(tracks.map(\.id) == ["so-1", "so-2"])
        let first = try #require(tracks.first)
        // Songs inside an album are shown with the album cover, as before.
        #expect(first.attributes.artwork?.coverArtID == "al-1_cover")
        #expect(first.relationships?.artists?.data.map(\.attributes.name) == ["Jay Chou", "Fei Yu-Ching"])
        #expect(first.relationships?.albumArtists?.data.map(\.id) == ["ar-1"])
        #expect(tracks[1].relationships?.artists?.data.map(\.id) == ["ar-1"])
        #expect(tracks[1].relationships?.albumArtists == nil)
    }

    @Test
    func `a server without OpenSubsonic fields falls back to the single artist`() async throws {
        let service = HostRoutedURLProtocol.makeService { _ in try Reply.ok(Reply.classicSong) }
        let song = try #require(try await service.song(id: "so-9").firstSong)

        #expect(song.attributes.artwork?.coverArtID == "al-9")
        #expect(song.attributes.genreNames == ["Rock"])
        #expect(song.relationships?.artists?.data.map(\.id) == ["ar-9"])
        #expect(song.relationships?.artists?.data.map(\.attributes.name) == ["Old Artist"])
        #expect(song.relationships?.albums?.data.first?.attributes.artwork?.coverArtID == "al-9")
        #expect(song.relationships?.albumArtists == nil)
    }

    @Test
    func `getArtist maps the artist and its albums`() async throws {
        let counter = Counter()
        let service = HostRoutedURLProtocol.makeService { request in
            counter.increment(request.url!.lastPathComponent)
            #expect(queryItems(request)["id"] == "ar-1")
            return try Reply.ok(Reply.artist)
        }
        let artist = try #require(try await service.artist(id: "ar-1").firstArtist)

        #expect(counter.value("getArtist.view") == 1)
        #expect(artist.attributes.name == "Jay Chou")
        #expect(artist.attributes.albumCount == 2)
        #expect(artist.attributes.sortName == "chou jay")
        #expect(artist.attributes.artwork?.coverArtID == "ar-1")
        let albums = artist.relationships?.albums?.data ?? []
        #expect(albums.map(\.id) == ["al-1", "al-2"])
        #expect(albums.map(\.attributes.artwork?.coverArtID) == ["al-1", "al-2"])
        #expect(albums.first?.attributes.trackCount == 10)
    }

    @Test
    func `getArtist answered without an artist object is empty, not an error`() async throws {
        let service = HostRoutedURLProtocol.makeService { _ in try Reply.ok([:]) }
        let response = try await service.artist(id: "ar-1")
        #expect(response.data.isEmpty)
    }

    @Test
    func `search3 maps artists with cover IDs and album counts`() async throws {
        let service = HostRoutedURLProtocol.makeService { request in
            let items = queryItems(request)
            #expect(items["artistCount"] == "7")
            #expect(items["songCount"] == "0")
            #expect(items["albumCount"] == "0")
            return try Reply.ok([
                "searchResult3": [
                    "artist": [
                        ["id": "ar-1", "name": "Jay Chou", "coverArt": "ar-1", "albumCount": 14, "sortName": "chou jay"],
                        ["id": "ar-5", "name": "No Cover"],
                    ],
                ],
            ])
        }
        let response = try await service.search(query: "jay", type: .artist, limit: 7, offset: 0)
        let artists = response.results.artists?.data ?? []
        #expect(artists.map(\.id) == ["ar-1", "ar-5"])
        #expect(artists.map(\.attributes.artwork?.coverArtID) == ["ar-1", nil])
        #expect(artists.map(\.attributes.albumCount) == [14, nil])
        #expect(artists.first?.attributes.sortName == "chou jay")
        #expect(response.results.artists?.next == nil)
    }

    @Test
    func `artwork URL for a cover ID is signed and carries the ID`() throws {
        let service = HostRoutedURLProtocol.makeService { _ in try Reply.ok([:]) }
        let url = try #require(service.artworkURL(coverArtID: "al-1").flatMap(URLComponents.init(string:)))
        let items = Dictionary((url.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        #expect(url.path == "/rest/getCoverArt.view")
        #expect(items["id"] == "al-1")
        #expect(items["u"] == "demo")
        #expect(service.artworkURL(coverArtID: "") == nil)
    }

    // MARK: Not found

    @Test
    func `only Subsonic error 70 inside a decoded response is not found`() async {
        let cases: [(name: String, reply: @Sendable (URLRequest) throws -> (statusCode: Int, body: Data), notFound: Bool)] = [
            ("error 70", { _ in try Reply.failed(code: 70, message: "Album not found") }, true),
            ("error 70 behind HTTP 404", { _ in try Reply.failed(code: 70, statusCode: 404) }, false),
            ("HTTP 404 from a proxy", { _ in Reply.raw("<html>Not Found</html>", statusCode: 404) }, false),
            ("HTTP 500", { _ in Reply.raw("", statusCode: 500) }, false),
            ("error 10", { _ in try Reply.failed(code: 10, message: "Required parameter is missing") }, false),
            ("error 0", { _ in try Reply.failed(code: 0, message: "Generic error") }, false),
            ("malformed JSON", { _ in Reply.raw("{\"subsonic-response\": {\"status\": ") }, false),
            ("not JSON", { _ in Reply.raw("<html>login</html>") }, false),
            ("transport", { _ in throw URLError(.notConnectedToInternet) }, false),
        ]
        for testCase in cases {
            let service = HostRoutedURLProtocol.makeService(handler: testCase.reply)
            let error = await caughtError { try await service.album(id: "al-1", bypassCache: true) }
            #expect(error != nil, "\(testCase.name) must fail")
            #expect(error?.isNotFound == testCase.notFound, "\(testCase.name)")
        }
    }

    @Test
    func `a malformed album entry fails the answer instead of shortening it`() async {
        let service = HostRoutedURLProtocol.makeService { _ in
            try Reply.ok(["album": ["id": "al-1", "name": "A", "song": [["id": "so-1", "title": "T"], ["title": "no id"]]]])
        }
        let error = await caughtError { try await service.album(id: "al-1") }
        guard case .decodingFailed = error else {
            Issue.record("expected decodingFailed, got \(String(describing: error))")
            return
        }
        #expect(error?.isNotFound == false)
    }

    @Test
    func `an album answer without an album object is empty, not not found`() async throws {
        let service = HostRoutedURLProtocol.makeService { _ in try Reply.ok([:]) }
        let response = try await service.album(id: "al-1")
        #expect(response.data.isEmpty)
    }

    // MARK: Cache bypass

    @Test
    func `bypassCache requests album, song and artist again and replaces the cached answer`() async throws {
        let counter = Counter()
        let title = LockedValue("First")
        let service = HostRoutedURLProtocol.makeService { request in
            let action = request.url!.lastPathComponent
            counter.increment(action)
            switch action {
            case "getAlbum.view":
                return try Reply.ok(["album": ["id": "al-1", "name": title.value]])
            case "getSong.view":
                return try Reply.ok(["song": ["id": "so-1", "title": title.value]])
            default:
                return try Reply.ok(["artist": ["id": "ar-1", "name": title.value]])
            }
        }

        #expect(try await service.album(id: "al-1").firstAlbum?.attributes.name == "First")
        #expect(try await service.song(id: "so-1").firstSong?.attributes.name == "First")
        #expect(try await service.artist(id: "ar-1").firstArtist?.attributes.name == "First")
        title.value = "Second"
        // Without the bypass the session cache answers.
        #expect(try await service.album(id: "al-1").firstAlbum?.attributes.name == "First")
        #expect(try await service.song(id: "so-1").firstSong?.attributes.name == "First")
        #expect(try await service.artist(id: "ar-1").firstArtist?.attributes.name == "First")
        #expect(try await service.album(id: "al-1", bypassCache: true).firstAlbum?.attributes.name == "Second")
        #expect(try await service.song(id: "so-1", bypassCache: true).firstSong?.attributes.name == "Second")
        #expect(try await service.artist(id: "ar-1", bypassCache: true).firstArtist?.attributes.name == "Second")
        // The new answer replaced the cached one.
        #expect(try await service.album(id: "al-1").firstAlbum?.attributes.name == "Second")
        #expect(counter.value("getAlbum.view") == 2)
        #expect(counter.value("getSong.view") == 2)
        #expect(counter.value("getArtist.view") == 2)
    }

    @Test
    func `a failed bypass keeps the cached answer`() async throws {
        let failing = LockedValue("no")
        let service = HostRoutedURLProtocol.makeService { _ in
            if failing.value == "yes" {
                throw URLError(.timedOut)
            }
            return try Reply.ok(["album": ["id": "al-1", "name": "Cached"]])
        }
        _ = try await service.album(id: "al-1")
        failing.value = "yes"
        let error = await caughtError { try await service.album(id: "al-1", bypassCache: true) }
        #expect(error != nil)
        #expect(try await service.album(id: "al-1").firstAlbum?.attributes.name == "Cached")
    }

    @Test
    func `concurrent refreshes of one album share one request`() async throws {
        let counter = Counter()
        let service = HostRoutedURLProtocol.makeService { request in
            counter.increment(request.url!.lastPathComponent)
            Thread.sleep(forTimeInterval: 0.3)
            return try Reply.ok(["album": ["id": "al-1", "name": "Shared"]])
        }
        async let first = service.album(id: "al-1", bypassCache: true)
        async let second = service.album(id: "al-1", bypassCache: true)
        async let third = service.album(id: "al-1", bypassCache: true)
        let names = try await [first, second, third].map { $0.firstAlbum?.attributes.name }
        #expect(names == ["Shared", "Shared", "Shared"])
        #expect(counter.value("getAlbum.view") == 1)
    }
}

private final class LockedValue: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: String

    init(_ value: String) {
        storage = value
    }

    var value: String {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

struct SearchCatalogRequestTests {
    @Test
    func `one search3 request asks for songs, albums and artists with their own offsets`() async throws {
        let counter = Counter()
        let service = HostRoutedURLProtocol.makeService { request in
            counter.increment("search3")
            let items = queryItems(request)
            #expect(request.url?.path == "/rest/search3.view")
            #expect(items["query"] == "爱情")
            #expect(items["songCount"] == "25")
            #expect(items["songOffset"] == "50")
            #expect(items["albumCount"] == "2")
            #expect(items["albumOffset"] == "0")
            #expect(items["artistCount"] == "0")
            return try Reply.ok([
                "searchResult3": [
                    "song": [["id": "so-1", "title": "Love", "artist": "A", "albumId": "al-1", "album": "B", "coverArt": "al-1"]],
                    "album": [
                        ["id": "al-1", "name": "B", "artist": "A", "songCount": 9],
                        ["id": "al-2", "name": "C", "artist": "A", "songCount": 3],
                    ],
                ],
            ])
        }
        let response = try await service.searchCatalog(
            query: " 爱情 ",
            songs: SearchPageWindow(count: 25, offset: 50),
            albums: SearchPageWindow(count: 2),
            artists: .none,
        )
        #expect(response.results.songs?.data.map(\.id) == ["so-1"])
        #expect(response.results.songs?.next == nil)
        #expect(response.results.albums?.data.map(\.id) == ["al-1", "al-2"])
        #expect(response.results.albums?.next == "offset:2")
        #expect(response.results.artists?.data.isEmpty == true)
        #expect(response.results.artists?.next == nil)

        // Search answers are never served from the session cache.
        _ = try await service.searchCatalog(
            query: "爱情",
            songs: SearchPageWindow(count: 25, offset: 50),
            albums: SearchPageWindow(count: 2),
            artists: .none,
        )
        #expect(counter.value("search3") == 2)
    }

    @Test
    func `an empty query is not sent`() async {
        let service = HostRoutedURLProtocol.makeService { _ in try Reply.ok([:]) }
        await #expect(throws: APIError.self) {
            try await service.searchCatalog(query: "  ", songs: SearchPageWindow(count: 5), albums: .none, artists: .none)
        }
    }
}
