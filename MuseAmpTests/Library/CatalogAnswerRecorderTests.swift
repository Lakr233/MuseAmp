//
//  CatalogAnswerRecorderTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing

/// Drives a real `APIClient` against a stubbed server, then records each
/// answer into a real catalog cache file.
struct CatalogAnswerRecorderTests {
    // MARK: Server identity

    @Test
    func `the server key ignores spelling and password but not host, port, path or account`() throws {
        func key(_ url: String, _ user: String = "alice") throws -> CatalogServerKey {
            let baseURL = try #require(URL(string: url))
            return try #require(APIClient.catalogServerKey(baseURL: baseURL, username: user))
        }
        let base = try key("https://music.example.com/rest")
        #expect(try key("https://MUSIC.example.com/rest/") == base)
        #expect(try key("https://music.example.com:443/rest") == base)
        #expect(try key("HTTPS://music.example.com/rest//") == base)
        #expect(try key("https://music.example.com:8443/rest") != base)
        #expect(try key("http://music.example.com/rest") != base)
        #expect(try key("https://music.example.com/navidrome/rest") != base)
        #expect(try key("https://other.example.com/rest") != base)
        #expect(try key("https://music.example.com/rest", "bob") != base)
        #expect(try key("https://music.example.com/rest", "Alice") != base)
        #expect(base.rawValue.count == 64)
        #expect(base.rawValue.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(APIClient.catalogServerKey(baseURL: URL(fileURLWithPath: "/tmp"), username: "alice") == nil)

        let server = CatalogStubServer()
        let client = server.makeClient(username: "alice", password: "one")
        let samePassword = server.makeClient(username: "alice", password: "two")
        #expect(client.catalogServerKey != nil)
        #expect(client.catalogServerKey == samePassword.catalogServerKey)
        #expect(client.catalogServerKey != server.makeClient(username: "bob").catalogServerKey)
    }

    // MARK: Answers

    @Test
    func `a complete album answer is stored with cover IDs, its songs and their album`() async throws {
        let harness = try CatalogRecorderHarness()
        defer { harness.cleanup() }
        harness.server.reply = { _ in try CatalogStubServer.ok(CatalogStubServer.album(songCount: 2)) }

        let outcome = await harness.recordAlbum("al-1")
        #expect(outcome == .stored(.written))
        let stored = try #require(await harness.cache.storedAlbum(id: "al-1", server: harness.key))
        #expect(stored.album.record.title == "Days Gone By")
        #expect(stored.album.record.coverArtID == "al-1_cover")
        #expect(stored.album.record.year == 2007)
        #expect(stored.album.record.artists.map(\.name) == ["Jay Chou", "Fei Yu-Ching"])
        #expect(stored.album.completeness == .complete)
        #expect(stored.album.trackIDs == ["so-1", "so-2"])
        // Songs inside an album answer show the album's cover.
        #expect(stored.songs["so-1"]?.record.coverArtID == "al-1_cover")
        #expect(stored.songs["so-2"]?.record.albumID == "al-1")
        #expect(stored.songs["so-1"]?.record.durationSeconds == 200)
    }

    @Test
    func `an album answer with fewer songs than it counts is partial`() async throws {
        let harness = try CatalogRecorderHarness()
        defer { harness.cleanup() }
        harness.server.reply = { _ in try CatalogStubServer.ok(CatalogStubServer.album(songCount: 5)) }
        #expect(await harness.recordAlbum("al-1") == .stored(.written))
        #expect(await harness.cache.album(id: "al-1", server: harness.key)?.completeness == .partial)
    }

    @Test
    func `failed, empty and malformed answers write nothing and keep the stored copy`() async throws {
        let harness = try CatalogRecorderHarness()
        defer { harness.cleanup() }
        harness.server.reply = { _ in try CatalogStubServer.ok(CatalogStubServer.album(songCount: 2)) }
        #expect(await harness.recordAlbum("al-1") == .stored(.written))
        let before = await harness.cache.storedAlbum(id: "al-1", server: harness.key)

        let attempts: [(reply: CatalogStubServer.Reply, expected: CatalogAnswerFailure)] = [
            ({ _ in throw URLError(.notConnectedToInternet) }, .transport),
            ({ _ in throw URLError(.timedOut) }, .transport),
            ({ _ in (500, Data("oops".utf8)) }, .server),
            ({ _ in (404, Data("<html>not here</html>".utf8)) }, .server),
            ({ _ in try CatalogStubServer.failed(code: 70, statusCode: 404) }, .server),
            ({ _ in try CatalogStubServer.failed(code: 40) }, .server),
            ({ _ in try CatalogStubServer.failed(code: 0) }, .server),
            ({ _ in try CatalogStubServer.ok([:]) }, .invalidAnswer),
            ({ _ in (200, Data("{\"subsonic-response\":".utf8)) }, .invalidAnswer),
            ({ _ in
                try CatalogStubServer.ok(["album": ["id": "al-1", "name": "A", "song": [["id": "so-1", "title": "T"], ["title": "no id"]]]])
            }, .invalidAnswer),
            ({ _ in try CatalogStubServer.ok(["album": ["id": "someone-else", "name": "Other"]]) }, .invalidAnswer),
        ]
        for (index, attempt) in attempts.enumerated() {
            harness.server.reply = attempt.reply
            let outcome = await harness.recordAlbum("al-1", bypassCache: true)
            #expect(outcome == .failed(attempt.expected), "attempt \(index)")
        }
        #expect(await harness.cache.storedAlbum(id: "al-1", server: harness.key) == before)
    }

    @Test
    func `only Subsonic error 70 marks an item not found, and a later answer restores it`() async throws {
        let harness = try CatalogRecorderHarness()
        defer { harness.cleanup() }
        harness.server.reply = { _ in try CatalogStubServer.ok(CatalogStubServer.album(songCount: 2)) }
        #expect(await harness.recordAlbum("al-1") == .stored(.written))

        harness.server.reply = { _ in try CatalogStubServer.failed(code: 70) }
        #expect(await harness.recordAlbum("al-1", bypassCache: true) == .notFound(.written))
        let gone = try #require(await harness.cache.album(id: "al-1", server: harness.key))
        #expect(gone.state == .notFound)
        #expect(gone.record.title == "Days Gone By")
        // Never seen before: nothing to mark, nothing invented.
        #expect(await harness.recordAlbum("never-seen", bypassCache: true) == .notFound(.unchanged))
        #expect(await harness.cache.album(id: "never-seen", server: harness.key) == nil)

        harness.server.reply = { _ in try CatalogStubServer.ok(CatalogStubServer.album(songCount: 2)) }
        #expect(await harness.recordAlbum("al-1", bypassCache: true) == .stored(.written))
        #expect(await harness.cache.album(id: "al-1", server: harness.key)?.state == .present)
    }

    @Test
    func `song and artist answers are stored, with the song's album as a stub`() async throws {
        let harness = try CatalogRecorderHarness()
        defer { harness.cleanup() }
        harness.server.reply = { request in
            switch request.url?.lastPathComponent {
            case "getSong.view":
                try CatalogStubServer.ok(CatalogStubServer.song)
            case "getArtist.view":
                try CatalogStubServer.ok(CatalogStubServer.artist)
            default:
                (500, Data())
            }
        }
        #expect(await harness.recordSong("so-9") == .stored(.written))
        let song = try #require(await harness.cache.song(id: "so-9", server: harness.key))
        #expect(song.record.albumID == "al-9")
        #expect(song.record.coverArtID == "al-9_cover")
        let stub = try #require(await harness.cache.album(id: "al-9", server: harness.key))
        #expect(stub.record.title == "Compilation")
        #expect(stub.record.artistName == "Various Artists")
        #expect(stub.completeness == .stub)

        #expect(await harness.recordArtist("ar-1") == .stored(.written))
        let artist = try #require(await harness.cache.storedArtist(id: "ar-1", server: harness.key))
        #expect(artist.artist.record.name == "Jay Chou")
        #expect(artist.artist.record.coverArtID == "ar-1_cover")
        #expect(artist.artist.albumIDs == ["al-1", "al-2"])
        #expect(artist.albums["al-2"]?.record.coverArtID == "al-2_cover")
        #expect(artist.artist.completeness == .complete)
    }

    @Test
    func `concurrent refreshes of one album keep the answer to the newest request`() async throws {
        let harness = try CatalogRecorderHarness()
        defer { harness.cleanup() }
        let older = Date(timeIntervalSince1970: 1_000_000)
        let newer = older.addingTimeInterval(5)
        func answer(_ title: String) -> CatalogAlbum {
            CatalogAlbum(
                id: "al-1",
                type: "albums",
                href: nil,
                attributes: CatalogAlbumAttributes(artistName: "Singer", name: title, trackCount: 1),
                relationships: CatalogAlbumRelationships(tracks: ResourceList(href: nil, next: nil, data: [
                    CatalogSong(
                        id: "so-1",
                        type: "songs",
                        href: nil,
                        attributes: CatalogSongAttributes(name: "\(title) Song", artistName: "Singer"),
                        relationships: nil,
                    ),
                ])),
            )
        }
        let newerAnswer = answer("Newer")
        let olderAnswer = answer("Older")
        async let first = CatalogAnswerRecorder.recordAlbum(
            .success(newerAnswer), albumID: "al-1", server: harness.key, requestedAt: newer, in: harness.cache,
        )
        async let second = CatalogAnswerRecorder.recordAlbum(
            .success(olderAnswer), albumID: "al-1", server: harness.key, requestedAt: older, in: harness.cache,
        )
        let outcomes = await [first, second]
        #expect(outcomes.contains(.stored(.written)))
        #expect(await harness.cache.album(id: "al-1", server: harness.key)?.record.title == "Newer")
        let late = await CatalogAnswerRecorder.recordAlbum(
            .success(answer("Older")), albumID: "al-1", server: harness.key, requestedAt: older, in: harness.cache,
        )
        #expect(late == .stored(.ignoredOlderAnswer))
    }

    @Test
    func `two servers and two accounts on one server keep apart, and sign-out removes one`() async throws {
        let harness = try CatalogRecorderHarness()
        defer { harness.cleanup() }
        let otherServer = CatalogStubServer()
        let accounts = [
            (harness.server.makeClient(username: "alice"), "Alice's"),
            (harness.server.makeClient(username: "bob"), "Bob's"),
            (otherServer.makeClient(username: "alice"), "Other server's"),
        ]
        harness.server.reply = { request in
            let user = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "u" }?.value
            return try CatalogStubServer.ok(CatalogStubServer.album(songCount: 2, title: user == "bob" ? "Bob's" : "Alice's"))
        }
        otherServer.reply = { _ in try CatalogStubServer.ok(CatalogStubServer.album(songCount: 2, title: "Other server's")) }

        var keys: [CatalogServerKey] = []
        for (client, _) in accounts {
            let key = try #require(client.catalogServerKey)
            keys.append(key)
            let outcome = await harness.record(album: "al-1", client: client, server: key)
            #expect(outcome == .stored(.written))
        }
        #expect(Set(keys).count == 3)
        for (index, (_, title)) in accounts.enumerated() {
            #expect(await harness.cache.album(id: "al-1", server: keys[index])?.record.title == title)
        }

        await harness.cache.removeAll(server: keys[0])
        #expect(await harness.cache.album(id: "al-1", server: keys[0]) == nil)
        #expect(await harness.cache.song(id: "so-1", server: keys[0]) == nil)
        #expect(await harness.cache.album(id: "al-1", server: keys[1])?.record.title == "Bob's")
        #expect(await harness.cache.album(id: "al-1", server: keys[2])?.record.title == "Other server's")
    }

    @Test
    func `an answer that arrives after sign-out stores nothing for that account`() async throws {
        let harness = try CatalogRecorderHarness()
        defer { harness.cleanup() }
        let otherServer = CatalogStubServer()
        let otherClient = otherServer.makeClient(username: "alice")
        let otherKey = try #require(otherClient.catalogServerKey)
        harness.server.reply = { request in
            switch request.url?.lastPathComponent {
            case "getAlbum.view": try CatalogStubServer.ok(CatalogStubServer.album(songCount: 2))
            case "getSong.view": try CatalogStubServer.ok(CatalogStubServer.song)
            case "search3.view": try CatalogStubServer.ok(CatalogStubServer.search)
            default: (500, Data())
            }
        }
        otherServer.reply = { _ in try CatalogStubServer.ok(CatalogStubServer.album(songCount: 2, title: "Other server's")) }

        // Requests that were in flight when the user signed out.
        let requestedAt = Date()
        let album = await Result { try await harness.client.album(id: "al-1") }
        let song = await Result { try await harness.client.song(id: "so-9") }
        let found = try await harness.client.searchAlbums(query: "jay", limit: 10, offset: 0)
        let otherAlbum = await Result { try await otherClient.album(id: "al-1") }
        #expect(!found.isEmpty)
        await harness.cache.removeAll(server: harness.key)

        let late = await CatalogAnswerRecorder.recordAlbum(
            album, albumID: "al-1", server: harness.key, requestedAt: requestedAt, in: harness.cache,
        )
        #expect(late == .stored(.ignoredOlderAnswer))
        #expect(await CatalogAnswerRecorder.recordSong(
            song, songID: "so-9", server: harness.key, requestedAt: requestedAt, in: harness.cache,
        ) == .stored(.ignoredOlderAnswer))
        await CatalogAnswerRecorder.recordStubs(albums: found, server: harness.key, requestedAt: requestedAt, in: harness.cache)
        #expect(await CatalogAnswerRecorder.recordAlbum(
            otherAlbum, albumID: "al-1", server: otherKey, requestedAt: requestedAt, in: harness.cache,
        ) == .stored(.written))
        #expect(await harness.cache.storedRowCounts().albums == 1)
        #expect(await harness.cache.album(id: "al-1", server: harness.key) == nil)
        #expect(await harness.cache.album(id: "al-1", server: otherKey)?.record.title == "Other server's")

        // Signing in to the same account again stores new answers as usual.
        #expect(await harness.recordAlbum("al-1", bypassCache: true) == .stored(.written))
        #expect(await harness.cache.album(id: "al-1", server: harness.key) != nil)
    }

    @Test
    func `no stored byte holds the user name, the password, a token or a URL`() async throws {
        let harness = try CatalogRecorderHarness(username: "catalog-user-zq7", password: "hunter2-pass-zq7")
        defer { harness.cleanup() }
        harness.server.reply = { request in
            switch request.url?.lastPathComponent {
            case "getAlbum.view": try CatalogStubServer.ok(CatalogStubServer.album(songCount: 2))
            case "getSong.view": try CatalogStubServer.ok(CatalogStubServer.song)
            case "getArtist.view": try CatalogStubServer.ok(CatalogStubServer.artist)
            case "search3.view": try CatalogStubServer.ok(CatalogStubServer.search)
            default: (500, Data())
            }
        }
        #expect(await harness.recordAlbum("al-1") == .stored(.written))
        #expect(await harness.recordSong("so-9") == .stored(.written))
        #expect(await harness.recordArtist("ar-1") == .stored(.written))
        let songs = try await harness.client.searchSongs(query: "jay", limit: 10, offset: 0)
        let albums = try await harness.client.searchAlbums(query: "jay", limit: 10, offset: 0)
        let artists = try await harness.client.searchArtists(query: "jay", limit: 10, offset: 0)
        #expect(!songs.isEmpty && !albums.isEmpty && !artists.isEmpty)
        // The answers do carry signed URLs; none of it may reach the file.
        #expect(songs.first?.attributes.artwork?.url?.contains("catalog-user-zq7") == true)
        await CatalogAnswerRecorder.recordStubs(
            songs: songs, albums: albums, artists: artists, server: harness.key, requestedAt: Date(), in: harness.cache,
        )
        #expect(await harness.cache.artist(id: "ar-5", server: harness.key) != nil)

        let bytes = try harness.cacheFileBytes()
        #expect(bytes.count > 0)
        for needle in ["catalog-user-zq7", "hunter2-pass-zq7", "&t=", "&s=", "&u=", "?u=", "&p=", "enc:", "http", "://", harness.server.host] {
            #expect(bytes.range(of: Data(needle.utf8)) == nil, "found \(needle)")
        }
    }

    @Test
    func `a stored cover ID becomes a signed URL only when it is shown`() throws {
        let server = CatalogStubServer()
        let client = server.makeClient(username: "alice")
        let url = try #require(client.artworkURL(coverArtID: "al-1_cover", width: 300, height: 300))
        #expect(url.host == server.host)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains { $0.name == "id" && $0.value == "al-1_cover" })
        #expect(query.contains { $0.name == "u" && $0.value == "alice" })
        #expect(client.artworkURL(coverArtID: "", width: 300, height: 300) == nil)

        let song = CatalogRecordMapper.catalogSong(
            CatalogSongRecord(songID: "s", title: "T", artistName: "A", albumID: "al-1", coverArtID: "al-1_cover"),
            artworkURL: { "https://display.test/\($0)" },
        )
        #expect(song.attributes.artwork?.url == "https://display.test/al-1_cover")
        #expect(song.attributes.artwork?.coverArtID == "al-1_cover")
        #expect(song.relationships?.albums?.data.first?.id == "al-1")
    }
}

// MARK: - Support

private final class CatalogRecorderHarness: @unchecked Sendable {
    let directory: URL
    let server = CatalogStubServer()
    let client: APIClient
    let key: CatalogServerKey
    let cache: CatalogMetadataCache

    init(username: String = "alice", password: String = "secret") throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CatalogRecorderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        client = server.makeClient(username: username, password: password)
        key = try #require(client.catalogServerKey)
        cache = CatalogMetadataCache(
            databaseURL: directory.appendingPathComponent("catalog_cache.sqlite"),
            automaticEviction: false,
            protectedIDs: { CatalogProtectedIDs() },
        )
    }

    func recordAlbum(_ id: String, bypassCache: Bool = false) async -> CatalogAnswerOutcome {
        await record(album: id, client: client, server: key, bypassCache: bypassCache)
    }

    func record(album id: String, client: APIClient, server: CatalogServerKey, bypassCache: Bool = false) async -> CatalogAnswerOutcome {
        let requestedAt = Date()
        let result = await Result { try await client.album(id: id, bypassCache: bypassCache) }
        return await CatalogAnswerRecorder.recordAlbum(result, albumID: id, server: server, requestedAt: requestedAt, in: cache)
    }

    func recordSong(_ id: String) async -> CatalogAnswerOutcome {
        let requestedAt = Date()
        let result = await Result { try await client.song(id: id) }
        return await CatalogAnswerRecorder.recordSong(result, songID: id, server: key, requestedAt: requestedAt, in: cache)
    }

    func recordArtist(_ id: String) async -> CatalogAnswerOutcome {
        let requestedAt = Date()
        let result = await Result { try await client.artist(id: id) }
        return await CatalogAnswerRecorder.recordArtist(result, artistID: id, server: key, requestedAt: requestedAt, in: cache)
    }

    /// Every byte of the cache and its journal files.
    func cacheFileBytes() throws -> Data {
        var bytes = Data()
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.hasPrefix("catalog_cache.sqlite") {
            try bytes.append(Data(contentsOf: directory.appendingPathComponent(name)))
        }
        return bytes
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private extension Result where Failure == Error {
    init(catching body: () async throws -> Success) async {
        do {
            self = try await .success(body())
        } catch {
            self = .failure(error)
        }
    }
}

/// A Subsonic server of its own per instance, routed by host name, so tests
/// running in parallel never see each other's replies.
final nonisolated class CatalogStubServer: @unchecked Sendable {
    typealias Reply = @Sendable (URLRequest) throws -> (statusCode: Int, body: Data)

    let host = "catalog-\(UUID().uuidString.lowercased()).stub.test"
    private let lock = NSLock()
    private var storedReply: Reply = { _ in (500, Data()) }

    var reply: Reply {
        get { lock.withLock { storedReply } }
        set { lock.withLock { storedReply = newValue } }
    }

    init() {
        CatalogStubURLProtocol.register(self)
    }

    func makeClient(username: String, password: String = "secret") -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogStubURLProtocol.self]
        return APIClient(
            pinnedConfiguration: SubsonicConfiguration(
                baseURL: URL(string: "https://\(host)/rest")!,
                username: username,
                password: password,
            ),
            session: URLSession(configuration: configuration),
        )
    }

    static func ok(_ payload: [String: Any]) throws -> (statusCode: Int, body: Data) {
        let body: [String: Any] = [
            "subsonic-response": ["status": "ok", "version": "1.16.1", "openSubsonic": true]
                .merging(payload) { _, new in new },
        ]
        return try (200, JSONSerialization.data(withJSONObject: body))
    }

    static func failed(code: Int, statusCode: Int = 200) throws -> (statusCode: Int, body: Data) {
        let body: [String: Any] = [
            "subsonic-response": ["status": "failed", "version": "1.16.1", "error": ["code": code, "message": "failure"]],
        ]
        return try (statusCode, JSONSerialization.data(withJSONObject: body))
    }

    static func album(songCount: Int, title: String = "Days Gone By") -> [String: Any] {
        [
            "album": [
                "id": "al-1",
                "name": title,
                "artist": "Jay Chou & Fei Yu-Ching",
                "artistId": "ar-1",
                "artists": [["id": "ar-1", "name": "Jay Chou"], ["id": "ar-2", "name": "Fei Yu-Ching"]],
                "coverArt": "al-1_cover",
                "songCount": songCount,
                "year": 2007,
                "genre": "Mandopop",
                "song": [
                    [
                        "id": "so-1", "title": "Shi Fen", "album": title, "albumId": "al-1",
                        "artist": "Jay Chou", "artistId": "ar-1", "coverArt": "so-1_cover", "track": 1, "duration": 200,
                    ],
                    ["id": "so-2", "title": "Second", "albumId": "al-1", "artist": "Jay Chou", "artistId": "ar-1", "track": 2],
                ],
            ],
        ]
    }

    static var song: [String: Any] {
        [
            "song": [
                "id": "so-9", "title": "Guest Track", "album": "Compilation", "albumId": "al-9",
                "artist": "Jay Chou", "artistId": "ar-1", "coverArt": "al-9_cover", "track": 3, "duration": 180,
                "albumArtists": [["id": "ar-va", "name": "Various Artists"]],
            ],
        ]
    }

    static var artist: [String: Any] {
        [
            "artist": [
                "id": "ar-1", "name": "Jay Chou", "coverArt": "ar-1_cover", "albumCount": 2,
                "album": [
                    ["id": "al-1", "name": "Days Gone By", "artist": "Jay Chou", "artistId": "ar-1", "coverArt": "al-1_cover", "year": 2007],
                    ["id": "al-2", "name": "Jay", "artist": "Jay Chou", "artistId": "ar-1", "coverArt": "al-2_cover", "year": 2000],
                ],
            ],
        ]
    }

    static var search: [String: Any] {
        [
            "searchResult3": [
                "artist": [["id": "ar-5", "name": "Jay Chou Band", "coverArt": "ar-5_cover", "albumCount": 1]],
                "album": [["id": "al-5", "name": "Jay Live", "artist": "Jay Chou Band", "artistId": "ar-5", "coverArt": "al-5_cover"]],
                "song": [[
                    "id": "so-5", "title": "Jay Song", "album": "Jay Live", "albumId": "al-5",
                    "artist": "Jay Chou Band", "artistId": "ar-5", "coverArt": "al-5_cover",
                ]],
            ],
        ]
    }
}

private final nonisolated class CatalogStubURLProtocol: URLProtocol {
    private final nonisolated class Routes: @unchecked Sendable {
        let lock = NSLock()
        var servers: [String: CatalogStubServer] = [:]
    }

    private static let routes = Routes()

    static func register(_ server: CatalogStubServer) {
        routes.lock.withLock { routes.servers[server.host] = server }
    }

    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let server = request.url?.host.flatMap { host in Self.routes.lock.withLock { Self.routes.servers[host] } }
        guard let url = request.url, let server else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        do {
            let reply = try server.reply(request)
            guard let response = HTTPURLResponse(url: url, statusCode: reply.statusCode, httpVersion: nil, headerFields: nil) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
