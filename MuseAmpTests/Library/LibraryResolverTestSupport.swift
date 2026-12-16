//
//  LibraryResolverTestSupport.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing

/// A network path the test sets by hand.
@MainActor
final class FakeNetworkPath: NetworkPathReporting {
    let connectionTypePublisher = CurrentValueSubject<NetworkMonitor.ConnectionType, Never>(.none)
    let hasReportedPublisher = CurrentValueSubject<Bool, Never>(false)

    func report(_ type: NetworkMonitor.ConnectionType) {
        if connectionTypePublisher.value != type {
            connectionTypePublisher.send(type)
        }
        if !hasReportedPublisher.value {
            hasReportedPublisher.send(true)
        }
    }
}

/// Scheduled work the test fires by hand.
@MainActor
final class ManualAlbumPageScheduler: AlbumPageScheduling {
    private struct Entry {
        let id: Int
        let delay: TimeInterval
        let action: @MainActor () -> Void
    }

    private var entries: [Entry] = []
    private var nextID = 0

    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AlbumPageTimer {
        let id = nextID
        nextID += 1
        entries.append(Entry(id: id, delay: delay, action: action))
        return AlbumPageTimer { [weak self] in
            self?.entries.removeAll { $0.id == id }
        }
    }

    var pendingDelays: [TimeInterval] {
        entries.map(\.delay)
    }

    /// Runs every pending entry with this delay.
    func fire(_ delay: TimeInterval) {
        let due = entries.filter { $0.delay == delay }
        entries.removeAll { $0.delay == delay }
        for entry in due {
            entry.action()
        }
    }
}

/// Counts server requests by endpoint.
final nonisolated class StubRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var endpoints: [String] = []

    func record(_ request: URLRequest) {
        let endpoint = request.url?.lastPathComponent.replacingOccurrences(of: ".view", with: "") ?? ""
        lock.withLock { endpoints.append(endpoint) }
    }

    func count(_ endpoint: String) -> Int {
        lock.withLock { endpoints.filter { $0 == endpoint }.count }
    }

    var total: Int {
        lock.withLock { endpoints.count }
    }
}

/// How the stub server answers.
nonisolated enum StubServerBehaviour: Sendable {
    /// Answers from the catalog the harness serves.
    case answering
    /// No answer at all (transport failure).
    case unreachable
    /// HTTP 500.
    case failing
}

/// A real library database, a real catalog cache, a real `APIClient`
/// against a stub server, a fake network path and the real resolver.
@MainActor
final class LibraryResolverHarness {
    let sandbox = TestLibrarySandbox()
    let library: MusicLibraryDatabase
    let server = CatalogStubServer()
    let requests = StubRequestLog()
    let client: APIClient
    let key: CatalogServerKey
    let cache: CatalogMetadataCache
    let network = FakeNetworkPath()
    let monitor: ServerAvailabilityMonitor
    let resolver: LibraryResolver
    private let catalogDirectory: URL
    private let behaviourBox = BehaviourBox()

    var behaviour: StubServerBehaviour {
        get { behaviourBox.value }
        set { behaviourBox.value = newValue }
    }

    /// Album payloads by ID and song payloads by ID the server knows.
    var albums: [String: [String: Any]] {
        get { behaviourBox.albums }
        set { behaviourBox.albums = newValue }
    }

    var songs: [String: [String: Any]] {
        get { behaviourBox.songs }
        set { behaviourBox.songs = newValue }
    }

    /// The `searchResult3` object every `search3` request gets, whatever
    /// its query (keys `song`, `album`, `artist`).
    var searchResult: [String: Any] {
        get { behaviourBox.searchResult }
        set { behaviourBox.searchResult = newValue }
    }

    /// Seconds each answer waits, to overlap requests.
    var answerDelay: TimeInterval {
        get { behaviourBox.delay }
        set { behaviourBox.delay = newValue }
    }

    init() throws {
        library = try sandbox.makeDatabase()
        catalogDirectory = sandbox.baseDirectory.appendingPathComponent("ResolverCatalog", isDirectory: true)
        try FileManager.default.createDirectory(at: catalogDirectory, withIntermediateDirectories: true)
        cache = CatalogMetadataCache(
            databaseURL: catalogDirectory.appendingPathComponent("catalog_cache.sqlite"),
            automaticEviction: false,
            protectedIDs: { CatalogProtectedIDs() },
        )
        client = server.makeClient(username: "alice")
        key = try #require(client.catalogServerKey)
        monitor = ServerAvailabilityMonitor(network: network, hasConfiguredServer: { true }, notificationCenter: NotificationCenter())
        resolver = LibraryResolver(
            database: library.databaseManager,
            catalog: cache,
            apiClient: client,
            availability: monitor,
        )
        let box = behaviourBox
        let log = requests
        server.reply = { request in
            log.record(request)
            return try box.reply(to: request)
        }
    }

    // MARK: Library

    @discardableResult
    func addToLibrary(
        songID: String,
        albumID: String,
        title: String,
        albumTitle: String,
        artistName: String = "Jay Chou",
        trackNumber: Int? = nil,
    ) async throws -> AudioTrackRecord {
        let record = AudioTrackRecord(
            trackID: songID,
            albumID: albumID,
            fileExtension: "m4a",
            relativePath: "\(albumID)/\(songID).m4a",
            fileSizeBytes: 1024,
            fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            durationSeconds: 200,
            title: title,
            artistName: artistName,
            albumTitle: albumTitle,
            albumArtistName: artistName,
            trackNumber: trackNumber,
            discNumber: 1,
            genreName: nil,
            composerName: nil,
            releaseDate: nil,
            hasEmbeddedLyrics: false,
            hasEmbeddedArtwork: false,
            sourceKind: .unknown,
            createdAt: Date(),
            updatedAt: Date(),
        )
        return try await sandbox.ingestTrack(record, into: library)
    }

    // MARK: Stored data

    /// A full `getAlbum` answer stored earlier.
    func storeAlbum(_ albumID: String, title: String, songs: [(id: String, title: String, number: Int)], at date: Date = Date()) async {
        _ = await cache.storeAlbum(
            CatalogAlbumRecord(albumID: albumID, title: title, artistName: "Jay Chou", coverArtID: "\(albumID)_cover", songCount: songs.count),
            tracks: songs.map { song in
                CatalogSongRecord(songID: song.id, title: song.title, artistName: "Jay Chou", albumID: albumID, albumTitle: title, trackNumber: song.number)
            },
            server: key,
            requestedAt: date,
        )
    }

    /// What a search result leaves: a header without songs.
    func storeSearchStub(_ albumID: String, title: String) async {
        _ = await cache.storeAlbumStubs(
            [CatalogAlbumRecord(albumID: albumID, title: title, artistName: "Jay Chou", coverArtID: "\(albumID)_cover")],
            server: key,
            requestedAt: Date(),
        )
    }

    // MARK: Server catalog

    func serve(album albumID: String, title: String, songs: [(id: String, title: String, number: Int)]) {
        albums[albumID] = Self.albumPayload(albumID, title: title, songs: songs)
        for song in songs {
            self.songs[song.id] = Self.songPayload(song.id, title: song.title, albumID: albumID, albumTitle: title, number: song.number)
        }
    }

    func serve(song songID: String, title: String, albumID: String?) {
        songs[songID] = Self.songPayload(songID, title: title, albumID: albumID, albumTitle: nil, number: 1)
    }

    static func albumPayload(_ albumID: String, title: String, songs: [(id: String, title: String, number: Int)]) -> [String: Any] {
        [
            "id": albumID,
            "name": title,
            "artist": "Jay Chou",
            "artistId": "ar-1",
            "coverArt": "\(albumID)_cover",
            "songCount": songs.count,
            "song": songs.map { song in
                songPayload(song.id, title: song.title, albumID: albumID, albumTitle: title, number: song.number)
            },
        ]
    }

    static func songPayload(_ songID: String, title: String, albumID: String?, albumTitle: String?, number: Int) -> [String: Any] {
        var payload: [String: Any] = [
            "id": songID, "title": title, "artist": "Jay Chou", "artistId": "ar-1", "track": number, "duration": 200,
        ]
        if let albumID {
            payload["albumId"] = albumID
            payload["coverArt"] = "\(albumID)_cover"
        }
        if let albumTitle {
            payload["album"] = albumTitle
        }
        return payload
    }

    // MARK: Network

    func setNetwork(_ state: AlbumPageNetwork) {
        // The server first: a path report can start a request at once.
        switch state {
        case .available:
            behaviour = .answering
            network.report(.wifi)
        case .absent:
            behaviour = .unreachable
            network.report(.none)
        case .serverUnreachable:
            behaviour = .unreachable
            network.report(.wifi)
        }
    }

    // MARK: Reading

    func snapshots(_ reference: AlbumReference, refresh: CatalogRefreshPolicy = .ifStale) async -> [ResolvedAlbum] {
        var result: [ResolvedAlbum] = []
        for await snapshot in resolver.albumUpdates(for: reference, refresh: refresh) {
            result.append(snapshot)
        }
        return result
    }

    func makeModel(_ reference: AlbumReference, scheduler: ManualAlbumPageScheduler) -> AlbumPageModel {
        AlbumPageModel(reference: reference, resolver: resolver, monitor: monitor, scheduler: scheduler)
    }
}

/// The three network situations of the behaviour matrix.
enum AlbumPageNetwork: CaseIterable, CustomTestStringConvertible {
    case available
    case absent
    case serverUnreachable

    var testDescription: String {
        switch self {
        case .available: "network available"
        case .absent: "no network"
        case .serverUnreachable: "server unreachable"
        }
    }
}

private final nonisolated class BehaviourBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: StubServerBehaviour = .answering
    private var storedAlbums: [String: [String: Any]] = [:]
    private var storedSongs: [String: [String: Any]] = [:]
    private var storedDelay: TimeInterval = 0
    private var storedSearchResult: [String: Any] = [:]

    var value: StubServerBehaviour {
        get { lock.withLock { storedValue } }
        set { lock.withLock { storedValue = newValue } }
    }

    var albums: [String: [String: Any]] {
        get { lock.withLock { storedAlbums } }
        set { lock.withLock { storedAlbums = newValue } }
    }

    var songs: [String: [String: Any]] {
        get { lock.withLock { storedSongs } }
        set { lock.withLock { storedSongs = newValue } }
    }

    var delay: TimeInterval {
        get { lock.withLock { storedDelay } }
        set { lock.withLock { storedDelay = newValue } }
    }

    var searchResult: [String: Any] {
        get { lock.withLock { storedSearchResult } }
        set { lock.withLock { storedSearchResult = newValue } }
    }

    func reply(to request: URLRequest) throws -> (statusCode: Int, body: Data) {
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        switch value {
        case .unreachable:
            throw URLError(.cannotConnectToHost)
        case .failing:
            return (500, Data())
        case .answering:
            break
        }
        let endpoint = request.url?.lastPathComponent.replacingOccurrences(of: ".view", with: "") ?? ""
        let id = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?.first { $0.name == "id" }?.value ?? ""
        switch endpoint {
        case "getAlbum":
            guard let album = albums[id] else {
                return try CatalogStubServer.failed(code: 70)
            }
            return try CatalogStubServer.ok(["album": album])
        case "getSong":
            guard let song = songs[id] else {
                return try CatalogStubServer.failed(code: 70)
            }
            return try CatalogStubServer.ok(["song": song])
        case "search3":
            return try CatalogStubServer.ok(["searchResult3": searchResult])
        default:
            return try CatalogStubServer.failed(code: 0)
        }
    }
}

/// Waits for a condition the main actor can read, up to `timeout`.
///
/// Returns as soon as the condition holds; the long cap is for CI, where
/// the whole suite runs in parallel on a few cores and one library read
/// can wait several seconds for a thread.
@MainActor
func waitUntil(timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline {
            return false
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return true
}
