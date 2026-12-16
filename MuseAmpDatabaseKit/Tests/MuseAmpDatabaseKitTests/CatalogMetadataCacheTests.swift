//
//  CatalogMetadataCacheTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing
@preconcurrency import WCDBSwift

final class CatalogTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date {
        lock.withLock { current }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

final class CatalogProtection: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: CatalogProtectedIDs? = CatalogProtectedIDs()

    var value: CatalogProtectedIDs? {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

struct CatalogCacheHarness {
    let directory: URL
    let clock = CatalogTestClock()
    let protection = CatalogProtection()
    let limits: CatalogCacheLimits

    init(limits: CatalogCacheLimits = CatalogCacheLimits()) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CatalogCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.limits = limits
    }

    var url: URL {
        directory.appendingPathComponent("catalog_cache.sqlite")
    }

    func makeCache() -> CatalogMetadataCache {
        let clock = clock
        let protection = protection
        return CatalogMetadataCache(
            databaseURL: url,
            limits: limits,
            logSink: { level, scope, message in
                if level == .critical {
                    FileHandle.standardError.write(Data("[\(level)] \(scope) \(message)\n".utf8))
                }
            },
            automaticEviction: false,
            clock: { clock.now },
            protectedIDs: { protection.value },
        )
    }

    func cleanup() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for name in names {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o644],
                    ofItemAtPath: directory.appendingPathComponent(name).path,
                )
            }
        }
        try? FileManager.default.removeItem(at: directory)
    }
}

let serverA = CatalogServerKey(rawValue: "server-a")
let serverB = CatalogServerKey(rawValue: "server-b")

func albumRecord(
    _ id: String,
    title: String = "Album",
    artist: String = "Artist",
    songCount: Int? = nil,
    cover: String? = nil,
    genre: String? = nil,
    artists: [CatalogArtistCreditRecord] = [],
    year: Int? = nil,
) -> CatalogAlbumRecord {
    CatalogAlbumRecord(
        albumID: id,
        title: title,
        artistName: artist,
        artists: artists,
        coverArtID: cover,
        year: year,
        genre: genre,
        songCount: songCount,
    )
}

func songRecord(_ id: String, title: String? = nil, album: String? = nil, track: Int? = nil) -> CatalogSongRecord {
    CatalogSongRecord(songID: id, title: title ?? "Song \(id)", artistName: "Artist", albumID: album, trackNumber: track)
}

func songs(_ ids: [String], album: String) -> [CatalogSongRecord] {
    ids.enumerated().map { songRecord($1, album: album, track: $0 + 1) }
}

struct CatalogMetadataCacheTests {
    // MARK: Album answers (DATA 10.7)

    @Test
    func `a complete album answer stores the header, the track list and the songs`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()

        let result = await cache.storeAlbum(
            albumRecord("al-1", title: "Fantasy", songCount: 3, cover: "cv-1"),
            tracks: songs(["s1", "s2", "s3"], album: "al-1"),
            server: serverA,
            requestedAt: harness.clock.now,
        )
        #expect(result == .written)

        let stored = try #require(await cache.storedAlbum(id: "al-1", server: serverA))
        #expect(stored.album.record.title == "Fantasy")
        #expect(stored.album.record.coverArtID == "cv-1")
        #expect(stored.album.trackIDs == ["s1", "s2", "s3"])
        #expect(stored.album.completeness == .complete)
        #expect(stored.album.state == .present)
        #expect(stored.album.fetchedAt == harness.clock.now)
        #expect(stored.album.isStale(now: harness.clock.now) == false)
        #expect(stored.album.isStale(now: harness.clock.now.addingTimeInterval(16 * 60)))
        #expect(Set(stored.songs.keys) == ["s1", "s2", "s3"])
        #expect(stored.songs["s2"]?.record.albumTitle == "Fantasy")
        #expect(stored.songs["s2"]?.completeness == .complete)

        let again = await cache.storeAlbum(
            albumRecord("al-1", title: "Fantasy", songCount: 3, cover: "cv-1"),
            tracks: songs(["s1", "s2", "s3"], album: "al-1"),
            server: serverA,
            requestedAt: harness.clock.now.addingTimeInterval(60),
        )
        #expect(again == .unchanged)
    }

    @Test
    func `a partial answer keeps stored songs it lacks, after its own`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        let start = harness.clock.now

        await cache.storeAlbum(albumRecord("al-1", songCount: 4), tracks: songs(["a", "b", "c", "d"], album: "al-1"), server: serverA, requestedAt: start)
        let result = await cache.storeAlbum(
            albumRecord("al-1", songCount: 4),
            tracks: songs(["b", "e"], album: "al-1"),
            server: serverA,
            requestedAt: start.addingTimeInterval(10),
        )
        #expect(result == .written)
        let album = try #require(await cache.album(id: "al-1", server: serverA))
        #expect(album.trackIDs == ["b", "e", "a", "c", "d"])
        #expect(album.completeness == .partial)
    }

    @Test
    func `an album answer without songs changes neither the list nor its completeness`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        let start = harness.clock.now

        await cache.storeAlbum(
            albumRecord("al-1", title: "Old", songCount: 2, cover: "cv-1", genre: "Pop"),
            tracks: songs(["a", "b"], album: "al-1"),
            server: serverA,
            requestedAt: start,
        )
        // Same answer shape a server gives when its song table is broken:
        // a header, an empty song list, a song count of 0 and no cover.
        await cache.storeAlbum(
            albumRecord("al-1", title: "Renamed", songCount: 0, cover: nil, genre: ""),
            tracks: [],
            server: serverA,
            requestedAt: start.addingTimeInterval(10),
        )
        let album = try #require(await cache.album(id: "al-1", server: serverA))
        #expect(album.record.title == "Renamed")
        #expect(album.record.coverArtID == "cv-1")
        #expect(album.record.genre == "Pop")
        #expect(album.record.songCount == 2)
        #expect(album.trackIDs == ["a", "b"])
        #expect(album.completeness == .complete)
        #expect(album.fetchedAt == start)
    }

    @Test
    func `a complete answer replaces the list and a filled field always wins`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        let start = harness.clock.now

        await cache.storeAlbum(albumRecord("al-1", title: "A", songCount: 3, cover: "cv-1"), tracks: songs(["a", "b", "c"], album: "al-1"), server: serverA, requestedAt: start)
        await cache.storeAlbum(albumRecord("al-1", title: "A2", songCount: 2, cover: ""), tracks: songs(["c", "a"], album: "al-1"), server: serverA, requestedAt: start.addingTimeInterval(1))
        let album = try #require(await cache.album(id: "al-1", server: serverA))
        #expect(album.trackIDs == ["c", "a"])
        #expect(album.record.title == "A2")
        #expect(album.record.coverArtID == "cv-1")
        #expect(album.completeness == .complete)
        // The dropped song stays stored on its own (a playlist may name it).
        #expect(await cache.song(id: "b", server: serverA) != nil)
    }

    @Test
    func `an answer to an older request is ignored`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        let start = harness.clock.now

        await cache.storeAlbum(albumRecord("al-1", title: "Newer", songCount: 1), tracks: songs(["a"], album: "al-1"), server: serverA, requestedAt: start.addingTimeInterval(5))
        let late = await cache.storeAlbum(albumRecord("al-1", title: "Older", songCount: 2), tracks: songs(["x", "y"], album: "al-1"), server: serverA, requestedAt: start)
        #expect(late == .ignoredOlderAnswer)
        let album = try #require(await cache.album(id: "al-1", server: serverA))
        #expect(album.record.title == "Newer")
        #expect(album.trackIDs == ["a"])
        #expect(await cache.song(id: "x", server: serverA) == nil)

        let lateNotFound = await cache.markNotFound(album: "al-1", server: serverA, requestedAt: start)
        #expect(lateNotFound == .ignoredOlderAnswer)
        #expect(await cache.album(id: "al-1", server: serverA)?.state == .present)
    }

    @Test
    func `concurrent refreshes of one album keep the newest answer`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        let start = harness.clock.now

        let offsets = Array(0 ..< 24).shuffled()
        await withTaskGroup(of: Void.self) { group in
            for offset in offsets {
                group.addTask {
                    await cache.storeAlbum(
                        albumRecord("al-1", title: "Answer \(offset)", songCount: 1),
                        tracks: [songRecord("s\(offset)", album: "al-1")],
                        server: serverA,
                        requestedAt: start.addingTimeInterval(TimeInterval(offset)),
                    )
                }
            }
        }
        let album = try #require(await cache.album(id: "al-1", server: serverA))
        #expect(album.record.title == "Answer 23")
        #expect(album.trackIDs == ["s23"])
        #expect(album.fetchedAt == start.addingTimeInterval(23))
    }

    // MARK: Stubs and not found

    @Test
    func `stubs fill only empty fields and never downgrade a full answer`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        let start = harness.clock.now

        await cache.storeAlbumStubs([albumRecord("al-1", title: "Stub Title", cover: nil)], server: serverA, requestedAt: harness.clock.now)
        let stub = try #require(await cache.album(id: "al-1", server: serverA))
        #expect(stub.completeness == .stub)
        #expect(stub.fetchedAt == nil)
        #expect(stub.trackIDs.isEmpty)

        await cache.storeAlbum(albumRecord("al-1", title: "Full Title", songCount: 1), tracks: songs(["a"], album: "al-1"), server: serverA, requestedAt: start)
        await cache.storeAlbumStubs([albumRecord("al-1", title: "Search Title", cover: "cv-9", genre: "Rock")], server: serverA, requestedAt: harness.clock.now)
        let album = try #require(await cache.album(id: "al-1", server: serverA))
        #expect(album.record.title == "Full Title")
        #expect(album.record.coverArtID == "cv-9")
        #expect(album.record.genre == "Rock")
        #expect(album.completeness == .complete)
        #expect(album.trackIDs == ["a"])
        #expect(album.fetchedAt == start)

        await cache.markNotFound(album: "al-1", server: serverA, requestedAt: start.addingTimeInterval(1))
        await cache.storeAlbumStubs([albumRecord("al-1", title: "Back Again")], server: serverA, requestedAt: harness.clock.now)
        #expect(await cache.album(id: "al-1", server: serverA)?.state == .notFound)

        // Song stubs follow the same rule.
        await cache.storeSongs([songRecord("s1", title: "Real")], server: serverA, requestedAt: start)
        await cache.storeSongStubs([songRecord("s1", title: "Stub"), songRecord("s2", title: "New Stub")], server: serverA, requestedAt: harness.clock.now)
        #expect(await cache.song(id: "s1", server: serverA)?.record.title == "Real")
        #expect(await cache.song(id: "s1", server: serverA)?.completeness == .complete)
        #expect(await cache.song(id: "s2", server: serverA)?.completeness == .stub)
    }

    @Test
    func `not found keeps the stored copy, a newer answer restores it, and it expires`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        let start = harness.clock.now

        await cache.storeAlbum(albumRecord("al-1", title: "Kept", songCount: 2), tracks: songs(["a", "b"], album: "al-1"), server: serverA, requestedAt: start)
        #expect(await cache.markNotFound(album: "al-1", server: serverA, requestedAt: start.addingTimeInterval(1)) == .written)
        var album = try #require(await cache.album(id: "al-1", server: serverA))
        #expect(album.state == .notFound)
        #expect(album.record.title == "Kept")
        #expect(album.trackIDs == ["a", "b"])
        #expect(album.fetchedAt == start.addingTimeInterval(1))

        await cache.storeAlbum(albumRecord("al-1", title: "Kept", songCount: 2), tracks: songs(["a", "b"], album: "al-1"), server: serverA, requestedAt: start.addingTimeInterval(2))
        album = try #require(await cache.album(id: "al-1", server: serverA))
        #expect(album.state == .present)

        // Unknown IDs are not invented.
        #expect(await cache.markNotFound(album: "unknown", server: serverA, requestedAt: start) == .unchanged)
        #expect(await cache.album(id: "unknown", server: serverA) == nil)

        await cache.markNotFound(song: "a", server: serverA, requestedAt: start.addingTimeInterval(3))
        harness.clock.advance(7 * 24 * 3600 + 10)
        #expect(await cache.song(id: "a", server: serverA) == nil)
        await cache.evictIfNeeded()
        #expect(await cache.storedRowCounts().songs == 1)
    }

    // MARK: Servers and accounts

    @Test
    func `two servers or accounts never see each other's rows, and sign-out removes one`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        let now = harness.clock.now

        await cache.storeAlbum(albumRecord("al-1", title: "On A", songCount: 1), tracks: songs(["s1"], album: "al-1"), server: serverA, requestedAt: now)
        await cache.storeAlbum(albumRecord("al-1", title: "On B", songCount: 1), tracks: songs(["s9"], album: "al-1"), server: serverB, requestedAt: now)
        await cache.storeArtistStubs([CatalogArtistRecord(artistID: "ar-1", name: "Only A")], server: serverA, requestedAt: harness.clock.now)

        #expect(await cache.album(id: "al-1", server: serverA)?.record.title == "On A")
        #expect(await cache.album(id: "al-1", server: serverB)?.record.title == "On B")
        #expect(await cache.storedAlbum(id: "al-1", server: serverB)?.album.trackIDs == ["s9"])
        #expect(await cache.song(id: "s1", server: serverB) == nil)
        #expect(await cache.artist(id: "ar-1", server: serverB) == nil)
        #expect(await cache.albums(artistKey: ArtistIdentity.key(for: "Artist"), server: serverB).map(\.record.title) == ["On B"])

        await cache.removeAll(server: serverA)
        #expect(await cache.album(id: "al-1", server: serverA) == nil)
        #expect(await cache.song(id: "s1", server: serverA) == nil)
        #expect(await cache.artist(id: "ar-1", server: serverA) == nil)
        #expect(await cache.album(id: "al-1", server: serverB)?.record.title == "On B")
        let counts = await cache.storedRowCounts()
        #expect(counts.albums == 1)
        #expect(counts.songs == 1)
        #expect(counts.servers == 1)
    }

    @Test
    func `answers to requests started before sign-out never store that account again`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        let inFlight = harness.clock.now
        await cache.storeAlbum(albumRecord("al-1", songCount: 1), tracks: songs(["s1"], album: "al-1"), server: serverA, requestedAt: inFlight)
        harness.clock.advance(10)
        await cache.removeAll(server: serverA)

        // Answers to requests that were in flight at sign-out.
        let late = await [
            cache.storeAlbum(albumRecord("al-2", songCount: 1), tracks: songs(["s2"], album: "al-2"), server: serverA, requestedAt: inFlight),
            cache.storeSongs([songRecord("s3")], server: serverA, requestedAt: inFlight),
            cache.storeArtist(CatalogArtistRecord(artistID: "ar-1", name: "A"), albums: [albumRecord("al-3")], server: serverA, requestedAt: inFlight),
            cache.storeAlbumStubs([albumRecord("al-4")], server: serverA, requestedAt: inFlight),
            cache.storeSongStubs([songRecord("s4")], server: serverA, requestedAt: inFlight),
            cache.storeArtistStubs([CatalogArtistRecord(artistID: "ar-2", name: "B")], server: serverA, requestedAt: inFlight),
            cache.markNotFound(album: "al-1", server: serverA, requestedAt: inFlight),
        ]
        #expect(late.allSatisfy { $0 == .ignoredOlderAnswer })
        // Another server or account is not affected.
        #expect(await cache.storeAlbumStubs([albumRecord("al-5")], server: serverB, requestedAt: inFlight) == .written)
        let counts = await cache.storedRowCounts()
        #expect(counts.albums == 1)
        #expect(counts.songs == 0)
        #expect(counts.artists == 0)

        // Signing in again: requests started after the removal store as usual.
        harness.clock.advance(1)
        let again = harness.clock.now
        #expect(await cache.storeAlbum(albumRecord("al-1", songCount: 1), tracks: songs(["s1"], album: "al-1"), server: serverA, requestedAt: again) == .written)
        #expect(await cache.storeAlbumStubs([albumRecord("al-6")], server: serverA, requestedAt: again) == .written)
        #expect(await cache.album(id: "al-1", server: serverA)?.completeness == .complete)
        // The account is tracked again, so the server limits still apply to it.
        #expect(await cache.storedRowCounts().servers == 2)
    }

    @Test
    func `at most three servers stay, and the one in use is never dropped for age`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()

        for index in 0 ..< 4 {
            let server = CatalogServerKey(rawValue: "server-\(index)")
            await cache.storeAlbumStubs([albumRecord("al-\(index)")], server: server, requestedAt: harness.clock.now)
            harness.clock.advance(120)
        }
        await cache.evictIfNeeded()
        #expect(await cache.album(id: "al-0", server: CatalogServerKey(rawValue: "server-0")) == nil)
        for index in 1 ..< 4 {
            #expect(await cache.album(id: "al-\(index)", server: CatalogServerKey(rawValue: "server-\(index)")) != nil)
        }

        harness.clock.advance(100 * 24 * 3600)
        harness.protection.value = CatalogProtectedIDs(albumIDs: ["al-1", "al-2", "al-3"])
        await cache.evictIfNeeded()
        #expect(await cache.album(id: "al-3", server: CatalogServerKey(rawValue: "server-3")) != nil)
        #expect(await cache.album(id: "al-1", server: CatalogServerKey(rawValue: "server-1")) == nil)
        #expect(await cache.storedRowCounts().servers == 1)
    }

    // MARK: Size and age

    @Test
    func `above a cap the least recently used rows go, protected ones never`() async throws {
        let harness = try CatalogCacheHarness(limits: CatalogCacheLimits(maximumAlbums: 10, maximumSongs: 12))
        defer { harness.cleanup() }
        let cache = harness.makeCache()

        // al-0 is the oldest and holds three songs; protecting it keeps them.
        await cache.storeAlbum(albumRecord("al-0", songCount: 3), tracks: songs(["p1", "p2", "p3"], album: "al-0"), server: serverA, requestedAt: harness.clock.now)
        for index in 1 ..< 15 {
            harness.clock.advance(60)
            await cache.storeAlbum(
                albumRecord("al-\(index)", songCount: 1),
                tracks: [songRecord("s\(index)", album: "al-\(index)")],
                server: serverA,
                requestedAt: harness.clock.now,
            )
        }
        harness.protection.value = CatalogProtectedIDs(albumIDs: ["al-0", "al-1"], songIDs: ["s2"])
        await cache.evictIfNeeded()

        let counts = await cache.storedRowCounts()
        #expect(counts.albums == 8)
        #expect(counts.songs <= 9)
        let remaining = await cache.albums(ids: (0 ..< 15).map { "al-\($0)" }, server: serverA)
        #expect(remaining["al-0"] != nil)
        #expect(remaining["al-1"] != nil)
        #expect(remaining["al-14"] != nil)
        #expect(remaining["al-2"] == nil)
        let kept = await cache.songs(ids: ["p1", "p2", "p3", "s2", "s14"], server: serverA)
        #expect(Set(kept.keys) == ["p1", "p2", "p3", "s2", "s14"])
        #expect(await cache.album(id: "al-0", server: serverA)?.trackIDs == ["p1", "p2", "p3"])
    }

    @Test
    func `without protected IDs nothing goes for age or size`() async throws {
        let harness = try CatalogCacheHarness(limits: CatalogCacheLimits(maximumAlbums: 2))
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        await cache.storeAlbumStubs((0 ..< 5).map { albumRecord("al-\($0)") }, server: serverA, requestedAt: harness.clock.now)
        harness.clock.advance(90 * 24 * 3600)
        harness.protection.value = nil
        await cache.evictIfNeeded()
        #expect(await cache.storedRowCounts().albums == 5)
    }

    @Test
    func `rows unread for sixty days go unless protected, and reads keep rows alive`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        await cache.storeAlbumStubs([albumRecord("old"), albumRecord("read"), albumRecord("mine")], server: serverA, requestedAt: harness.clock.now)
        harness.clock.advance(40 * 24 * 3600)
        _ = await cache.album(id: "read", server: serverA)
        harness.clock.advance(30 * 24 * 3600)
        harness.protection.value = CatalogProtectedIDs(albumIDs: ["mine"])
        await cache.evictIfNeeded()
        let remaining = await cache.albums(ids: ["old", "read", "mine"], server: serverA)
        #expect(Set(remaining.keys) == ["read", "mine"])
    }

    @Test
    func `a track list naming an evicted song counts as partial`() async throws {
        let harness = try CatalogCacheHarness(limits: CatalogCacheLimits(maximumSongs: 2))
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        await cache.storeAlbum(albumRecord("al-1", songCount: 3), tracks: songs(["a", "b", "c"], album: "al-1"), server: serverA, requestedAt: harness.clock.now)
        harness.clock.advance(60)
        _ = await cache.song(id: "c", server: serverA)
        harness.clock.advance(7 * 3600)
        _ = await cache.song(id: "c", server: serverA)
        await cache.evictIfNeeded()
        let album = try #require(await cache.album(id: "al-1", server: serverA))
        #expect(album.trackIDs == ["c"])
        #expect(album.completeness == .partial)
    }

    // MARK: Damaged files

    @Test
    func `a file that is not a database costs nothing but a refresh`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        try Data(repeating: 0x5A, count: 8192).write(to: harness.url)
        let cache = harness.makeCache()

        #expect(await cache.album(id: "al-1", server: serverA) == nil)
        let result = await cache.storeAlbum(albumRecord("al-1", songCount: 1), tracks: songs(["a"], album: "al-1"), server: serverA, requestedAt: harness.clock.now)
        #expect(result == .written)
        #expect(await cache.album(id: "al-1", server: serverA)?.trackIDs == ["a"])
    }

    @Test
    func `a damaged file found while writing is recreated and the write lands`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        var cache: CatalogMetadataCache? = harness.makeCache()
        await cache?.storeAlbumStubs([albumRecord("before")], server: serverA, requestedAt: harness.clock.now)
        cache = nil
        // Overwrite the header page and some of the next with garbage.
        let handle = try FileHandle(forWritingTo: harness.url)
        try handle.write(contentsOf: Data(repeating: 0xFF, count: 6000))
        try handle.close()

        let reopened = harness.makeCache()
        let result = await reopened.storeAlbumStubs([albumRecord("after")], server: serverA, requestedAt: harness.clock.now)
        #expect(result == .written)
        #expect(await reopened.album(id: "after", server: serverA) != nil)
    }

    @Test
    func `an unreadable file is replaced`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        var cache: CatalogMetadataCache? = harness.makeCache()
        await cache?.storeAlbumStubs([albumRecord("before")], server: serverA, requestedAt: harness.clock.now)
        cache = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: harness.url.path)

        let reopened = harness.makeCache()
        #expect(await reopened.storeAlbumStubs([albumRecord("after")], server: serverA, requestedAt: harness.clock.now) == .written)
        #expect(await reopened.album(id: "after", server: serverA) != nil)
    }

    @Test
    func `a file from a newer version is replaced`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        var cache: CatalogMetadataCache? = harness.makeCache()
        await cache?.storeAlbumStubs([albumRecord("before")], server: serverA, requestedAt: harness.clock.now)
        cache = nil
        let database = WCDBSwift.Database(at: harness.url.path)
        try database.setMetaValue("99", in: CatalogMetadataCache.metaTableName, for: "schema_version")
        database.close()

        let reopened = harness.makeCache()
        #expect(await reopened.album(id: "before", server: serverA) == nil)
        #expect(await reopened.storeAlbumStubs([albumRecord("after")], server: serverA, requestedAt: harness.clock.now) == .written)
    }

    @Test
    func `removeAll deletes the file and the cache keeps working`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        await cache.storeAlbumStubs([albumRecord("a")], server: serverA, requestedAt: harness.clock.now)
        await cache.storeAlbumStubs([albumRecord("b")], server: serverB, requestedAt: harness.clock.now)
        await cache.removeAll()
        #expect(await cache.album(id: "a", server: serverA) == nil)
        #expect(await cache.album(id: "b", server: serverB) == nil)
        #expect(await cache.storeAlbumStubs([albumRecord("c")], server: serverA, requestedAt: harness.clock.now) == .written)
        #expect(await cache.storedRowCounts().servers == 1)
    }

    // MARK: Search and artists

    @Test
    func `search candidates match folded text per server and skip not-found rows`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()

        // Written before folding is configured: folded when it is.
        await cache.storeSongStubs([CatalogSongRecord(songID: "s1", title: "Qing Hua Ci", artistName: "Jay Chou", albumTitle: "On the Run")], server: serverA, requestedAt: harness.clock.now)
        await cache.configureSearchText(CatalogSearchTextFolding(version: 1) { $0.lowercased() })
        await cache.storeAlbumStubs([albumRecord("al-1", title: "Fantasy", artist: "Jay Chou")], server: serverA, requestedAt: harness.clock.now)
        await cache.storeAlbumStubs([albumRecord("al-2", title: "Fantasy", artist: "Jay Chou")], server: serverB, requestedAt: harness.clock.now)
        await cache.storeArtistStubs([CatalogArtistRecord(artistID: "ar-1", name: "Jay Chou")], server: serverA, requestedAt: harness.clock.now)
        await cache.storeAlbumStubs([albumRecord("al-3", title: "Gone", artist: "Jay Chou")], server: serverA, requestedAt: harness.clock.now)
        await cache.storeAlbum(albumRecord("al-3", title: "Gone", artist: "Jay Chou", songCount: 1), tracks: songs(["x"], album: "al-3"), server: serverA, requestedAt: harness.clock.now)
        await cache.markNotFound(album: "al-3", server: serverA, requestedAt: harness.clock.now)

        let jay = await cache.searchCandidates(terms: ["jay"], server: serverA, limitPerKind: 10)
        #expect(jay.songs.map(\.record.songID) == ["s1"])
        #expect(jay.albums.map(\.record.albumID) == ["al-1"])
        #expect(jay.artists.map(\.record.artistID) == ["ar-1"])

        let both = await cache.searchCandidates(terms: ["jay", "run"], server: serverA, limitPerKind: 10)
        #expect(both.songs.map(\.record.songID) == ["s1"])
        #expect(both.albums.isEmpty)
        #expect(await cache.searchCandidates(terms: ["JAY"], server: serverA, limitPerKind: 10).isEmpty)
        #expect(await cache.searchCandidates(terms: [], server: serverA, limitPerKind: 10).isEmpty)
        #expect(await cache.searchCandidates(terms: ["fantasy"], server: serverB, limitPerKind: 10).albums.map(\.record.albumID) == ["al-2"])

        // A new folding version folds every row again.
        await cache.configureSearchText(CatalogSearchTextFolding(version: 2) { $0.uppercased() })
        #expect(await cache.searchCandidates(terms: ["JAY"], server: serverA, limitPerKind: 10).songs.map(\.record.songID) == ["s1"])
    }

    @Test
    func `albums are found under every main credit of their artist`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        await cache.storeAlbumStubs([
            albumRecord(
                "duet",
                title: "Duet",
                artist: "周杰伦 & 费玉清",
                artists: [CatalogArtistCreditRecord(id: "ar-1", name: "周杰伦"), CatalogArtistCreditRecord(id: "ar-2", name: "费玉清")],
                year: 2007,
            ),
            albumRecord("solo", title: "Solo", artist: "周杰伦", year: 2010),
            albumRecord("other", title: "Other", artist: "Someone Else"),
        ], server: serverA, requestedAt: harness.clock.now)

        #expect(await cache.albums(artistKey: ArtistIdentity.key(for: "周杰伦"), server: serverA).map(\.record.albumID) == ["solo", "duet"])
        #expect(await cache.albums(artistKey: ArtistIdentity.key(for: "费玉清"), server: serverA).map(\.record.albumID) == ["duet"])
        #expect(await cache.albums(artistKey: ArtistIdentity.key(for: "周杰倫"), server: serverA).count == 2)
        #expect(await cache.albums(artistKey: "", server: serverA).isEmpty)
    }

    @Test
    func `an artist answer stores its album list with the album-list rules`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        let start = harness.clock.now
        let artist = CatalogArtistRecord(artistID: "ar-1", name: "Jay Chou", coverArtID: "ar-1", albumCount: 3)

        await cache.storeArtist(artist, albums: [albumRecord("a1"), albumRecord("a2"), albumRecord("a3")], server: serverA, requestedAt: start)
        var stored = try #require(await cache.storedArtist(id: "ar-1", server: serverA))
        #expect(stored.artist.albumIDs == ["a1", "a2", "a3"])
        #expect(stored.artist.completeness == .complete)
        #expect(Set(stored.albums.keys) == ["a1", "a2", "a3"])
        #expect(stored.albums["a1"]?.completeness == .stub)

        await cache.storeArtist(artist, albums: [albumRecord("a3")], server: serverA, requestedAt: start.addingTimeInterval(1))
        stored = try #require(await cache.storedArtist(id: "ar-1", server: serverA))
        #expect(stored.artist.albumIDs == ["a3", "a1", "a2"])
        #expect(stored.artist.completeness == .partial)

        await cache.storeArtist(artist, albums: [], server: serverA, requestedAt: start.addingTimeInterval(2))
        await cache.storeArtist(CatalogArtistRecord(artistID: "ar-1", name: ""), albums: nil, server: serverA, requestedAt: start.addingTimeInterval(3))
        stored = try #require(await cache.storedArtist(id: "ar-1", server: serverA))
        #expect(stored.artist.albumIDs == ["a3", "a1", "a2"])
        #expect(stored.artist.record.name == "Jay Chou")
        #expect(stored.artist.record.coverArtID == "ar-1")
        #expect(await cache.artists(artistKey: ArtistIdentity.key(for: "jay chou"), server: serverA).map(\.record.artistID) == ["ar-1"])
    }

    @Test
    func `answers without an ID write nothing`() async throws {
        let harness = try CatalogCacheHarness()
        defer { harness.cleanup() }
        let cache = harness.makeCache()
        #expect(await cache.storeAlbum(albumRecord(""), tracks: [], server: serverA, requestedAt: harness.clock.now) == .ignoredEmptyAnswer)
        #expect(await cache.storeSongs([songRecord("")], server: serverA, requestedAt: harness.clock.now) == .ignoredEmptyAnswer)
        #expect(await cache.storeAlbumStubs([], server: serverA, requestedAt: harness.clock.now) == .ignoredEmptyAnswer)
        #expect(FileManager.default.fileExists(atPath: harness.url.path) == false)
    }
}
