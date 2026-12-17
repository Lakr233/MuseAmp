//
//  BrowseQueryTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing

/// The browse lists over the upgraded v1 fixture.
@Suite(.serialized)
struct BrowseQueryTests {
    private func readyManager() async throws -> (DatabaseIntegrityFixture, DatabaseManager) {
        let fixture = try DatabaseIntegrityFixture()
        try LibraryFixture.v1.install(into: fixture.paths)
        let manager = await fixture.makeManager()
        try await manager.initialize()
        try await manager.maintainBrowseIndexIfNeeded()
        return (fixture, manager)
    }

    private func expectSections(_ sections: [LibraryIndexSection], cover count: Int) {
        var next = 0
        var letters = Set<String>()
        for section in sections {
            #expect(section.range.lowerBound == next)
            #expect(!section.range.isEmpty)
            #expect(letters.insert(section.letter).inserted, "letter \(section.letter) repeats")
            next = section.range.upperBound
        }
        #expect(next == count)
        if let last = sections.last, sections.contains(where: { $0.letter == "#" }) {
            #expect(last.letter == "#")
        }
    }

    @Test
    func `songs follow key order with one section per letter`() async throws {
        let (fixture, manager) = try await readyManager()
        defer { try? fixture.cleanup() }
        let store = try manager.testIndexStore
        let keys = try BrowseSnapshot(store).keys
        let titleOrder = keys.sorted { ($0.titleSortKey, $0.trackID) < ($1.titleSortKey, $1.trackID) }.map(\.trackID)

        let songs = try manager.songs(order: .title)
        #expect(songs.isComplete)
        #expect(songs.rows.map(\.trackID) == titleOrder)
        expectSections(songs.sections, cover: songs.rows.count)
        // 晴天 sorts under Q with the Latin titles.
        if let qing = songs.rows.firstIndex(where: { $0.title == "晴天" }) {
            #expect(songs.sections.first { $0.range.contains(qing) }?.letter == "Q")
        }

        for order in [LibrarySongOrder.artist, .album] {
            let list = try manager.songs(order: order)
            #expect(list.rows.count == 157)
            expectSections(list.sections, cover: list.rows.count)
        }
        // Album order keeps discs and track numbers, unnumbered last.
        let white = try manager.songs(order: .album, scope: .album(id: "alb-white")).rows.map(\.trackID)
        #expect(white == ["alb-white-d1t1", "alb-white-d1t2", "alb-white-d2t1", "alb-white-dxtx"])

        let recent = try manager.songs(order: .recentlyAdded).rows
        let records = try Dictionary(uniqueKeysWithValues: manager.allTracks().map { ($0.trackID, $0) })
        #expect(zip(recent, recent.dropFirst()).allSatisfy { records[$0.trackID]!.createdAt >= records[$1.trackID]!.createdAt })
        #expect(try manager.songs(order: .duration).sections.isEmpty)
    }

    @Test
    func `albums: compilations, unknown last, owners and appears-on`() async throws {
        let (fixture, manager) = try await readyManager()
        defer { try? fixture.cleanup() }

        let albums = try manager.albums(order: .artist)
        #expect(albums.isComplete)
        #expect(albums.rows.count == 27)
        expectSections(albums.sections, cover: albums.rows.count)
        let comp = try #require(albums.rows.first { $0.albumID == "alb-comp" })
        #expect(comp.isCompilation)
        #expect(comp.artistName == AlbumArtistResolver.variousArtistsName)
        // Unknown artist albums are the last rows.
        let kinds = albums.rows.map { $0.artistKind ?? .artist }
        if let firstUnknown = kinds.firstIndex(of: .unknown) {
            #expect(kinds[firstUnknown...].allSatisfy { $0 == .unknown })
        }

        let nick = ArtistIdentity.key(for: "Nick Cave")
        let owned = try manager.albums(order: .title, scope: .ownedBy(artistKey: nick)).rows.map(\.albumID)
        #expect(owned == ["alb-nick-solo"])
        // An also-on owner (Nick Cave on "Nick Cave & The Bad Seeds") is in
        // appears-on, never missing from both lists.
        let appears = try manager.albums(order: .title, scope: .appearsOn(artistKey: nick)).rows.map(\.albumID)
        #expect(appears == ["alb-nick"])

        let rihanna = ArtistIdentity.key(for: "Rihanna")
        #expect(try manager.albums(order: .title, scope: .appearsOn(artistKey: rihanna)).rows.map(\.albumID) == ["alb-comp"])
        let jay = try #require(try manager.album(albumID: "alb-jay"))
        #expect(jay.year == 2003)
        #expect(jay.owners?.map(\.name) == ["周杰伦"])
    }

    @Test
    func `artists: guests unlisted, variants merged, unknown last`() async throws {
        let (fixture, manager) = try await readyManager()
        defer { try? fixture.cleanup() }

        let listed = try manager.artists()
        #expect(listed.isComplete)
        expectSections(listed.sections, cover: listed.rows.count)
        #expect(listed.rows.last?.kind == .unknown)
        #expect(listed.rows.contains { $0.kind == .compilation } == false)

        // 周杰伦 and 周杰倫 are one artist with every song.
        let jay = try #require(try manager.artist(key: ArtistIdentity.key(for: "周杰倫")))
        #expect(jay.songCount == 7)
        #expect(listed.rows.filter { $0.key == jay.key }.count == 1)

        // 杨瑞代 only guests: not listed, still reachable.
        let guest = try #require(try manager.artist(key: ArtistIdentity.key(for: "杨瑞代")))
        #expect(guest.isListed == false)
        #expect(guest.guestSongCount == 1)
        #expect(listed.rows.contains { $0.key == guest.key } == false)
        let all = try manager.artists(includeUnlisted: true)
        #expect(all.rows.contains { $0.key == guest.key })
        #expect(all.rows.count > listed.rows.count)
    }

    @Test
    func `artist page and play queue`() async throws {
        let (fixture, manager) = try await readyManager()
        defer { try? fixture.cleanup() }
        let jayKey = ArtistIdentity.key(for: "周杰伦")
        let page = try #require(try manager.artistPage(key: jayKey))
        #expect(page.ownAlbums.map(\.albumID) == ["alb-jay2", "alb-jay"])
        #expect(page.songs.count == 7)
        let limited = try #require(try manager.artistPage(key: jayKey, songLimit: 2))
        #expect(limited.songs.count == 2)

        // Newest album first, each in track order.
        let queue = try manager.artistPlaybackQueue(key: jayKey).map(\.trackID)
        #expect(queue == ["alb-jay2-t1", "alb-jay2-t2", "alb-jay2-t3", "alb-jay-t1", "alb-jay-t2", "alb-jay-t3", "alb-jay-t4"])

        // Guest appearances come after own songs.
        let rihanna = try manager.artistPlaybackQueue(key: ArtistIdentity.key(for: "Rihanna")).map(\.trackID)
        #expect(rihanna == ["alb-comp-t1", "alb-comp-t2"])
        #expect(try manager.artistPage(key: "no-such-artist") == nil)
        #expect(try manager.knownCreditKeys().contains(ArtistIdentity.key(for: "Simon & Garfunkel")))
    }

    @Test
    func `limited lists are the first rows of the whole list`() async throws {
        let (fixture, manager) = try await readyManager()
        defer { try? fixture.cleanup() }

        let songs = try manager.songs(order: .recentlyAdded).rows
        #expect(try manager.songs(order: .recentlyAdded, limit: 5).rows == Array(songs.prefix(5)))

        let albums = try manager.albums(order: .recentlyAdded).rows
        let firstAlbums = try manager.albums(order: .recentlyAdded, limit: 4).rows
        #expect(firstAlbums == Array(albums.prefix(4)))
        // Owners are read for the albums returned, not dropped.
        #expect(firstAlbums.map(\.owners) == albums.prefix(4).map(\.owners))

        let listed = try manager.artists().rows.filter { !$0.key.isEmpty }
        let top = try manager.artistsBySongCount(limit: 4)
        #expect(top.count == 4)
        #expect(top.map(\.songCount) == Array(listed.map(\.songCount).sorted(by: >).prefix(4)))
        #expect(top.allSatisfy { $0.isListed && !$0.key.isEmpty })
    }

    @Test
    func `lists before the index is ready fall back without sections`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        try LibraryFixture.v1.install(into: fixture.paths)
        let manager = await fixture.makeManager()
        try await manager.initialize()

        let songs = try manager.songs(order: .album, scope: .album(id: "alb-white"))
        #expect(songs.isComplete == false)
        #expect(songs.rows.map(\.trackID) == ["alb-white-d1t1", "alb-white-d1t2", "alb-white-d2t1", "alb-white-dxtx"])
        let albums = try manager.albums(order: .trackCount)
        #expect(albums.isComplete == false)
        #expect(albums.rows.count == 27)
        #expect(albums.sections.isEmpty)
        #expect(try manager.albums(order: .trackCount, limit: 3).rows == Array(albums.rows.prefix(3)))
        #expect(try manager.songs(order: .album, scope: .album(id: "alb-white"), limit: 2).rows.count == 2)
        #expect(try manager.album(albumID: "alb-jay")?.trackCount == 4)
    }

    @Test
    func `artwork cache changes move album covers`() async throws {
        let (fixture, manager) = try await readyManager()
        defer { try? fixture.cleanup() }
        let recorder = ChangeRecorder(manager)
        #expect(try manager.album(albumID: "alb-ac")?.artworkTrackID == nil)

        try FileManager.default.createDirectory(at: fixture.paths.artworkCacheDirectory, withIntermediateDirectories: true)
        try Data("art".utf8).write(to: fixture.paths.artworkCacheURL(for: "alb-ac-t2"))
        manager.artworkCacheDidChange(trackIDs: ["alb-ac-t2"])
        #expect(try manager.album(albumID: "alb-ac")?.artworkTrackID == "alb-ac-t2")
        let changes = await recorder.waitForChanges(count: 1)
        #expect(changes.contains { $0.albumIDs.contains("alb-ac") })

        // Nothing changed: no new batch.
        manager.artworkCacheDidChange(trackIDs: ["alb-ac-t2"])
        try await Task.sleep(for: .milliseconds(100))
        #expect(recorder.changes.count == changes.count)
    }
}
