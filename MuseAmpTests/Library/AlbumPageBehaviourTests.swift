//
//  AlbumPageBehaviourTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// The album page's behaviour matrix (UI 7.4): every kind of album the app
/// opens, with the network available, absent and the server unreachable,
/// through the real page model, resolver, library database, catalog cache
/// and `APIClient` against a stub server.
///
/// - Opening shows what is known.
/// - A failed refresh removes nothing.
/// - The page recovers when the network returns.
@MainActor
struct AlbumPageBehaviourTests {
    enum AlbumKind: CaseIterable, CustomTestStringConvertible {
        case fullyDownloaded
        case partlyDownloaded
        case onlyStored
        case onlySearchStub
        case onlySongStubs
        case unknownAlbum
        case songWithoutAlbumID

        var testDescription: String {
            switch self {
            case .fullyDownloaded: "fully downloaded album"
            case .partlyDownloaded: "partly downloaded album"
            case .onlyStored: "album only in the catalog cache"
            case .onlySearchStub: "album only known from a search result"
            case .onlySongStubs: "album only known from stored songs"
            case .unknownAlbum: "the unknown album"
            case .songWithoutAlbumID: "a song without an album ID"
            }
        }
    }

    private static let serverSongs = [(id: "so-1", title: "Shi Fen", number: 1), (id: "so-2", title: "Second", number: 2)]
    private static let songAlbumSongs = [(id: "so-9", title: "Guest Track", number: 1), (id: "so-10", title: "Other", number: 2)]

    /// Sets up the kind and returns the reference the app would open it
    /// with.
    private func prepare(_ kind: AlbumKind, in harness: LibraryResolverHarness) async throws -> AlbumReference {
        harness.serve(album: "al-1", title: "Days Gone By", songs: Self.serverSongs)
        harness.serve(album: "al-9", title: "Compilation", songs: Self.songAlbumSongs)
        switch kind {
        case .fullyDownloaded:
            try await harness.addToLibrary(songID: "so-1", albumID: "al-1", title: "Shi Fen", albumTitle: "Days Gone By", trackNumber: 1)
            try await harness.addToLibrary(songID: "so-2", albumID: "al-1", title: "Second", albumTitle: "Days Gone By", trackNumber: 2)
            return AlbumReference(albumID: "al-1", title: "Days Gone By", artistName: "Jay Chou")
        case .partlyDownloaded:
            try await harness.addToLibrary(songID: "so-1", albumID: "al-1", title: "Shi Fen", albumTitle: "Days Gone By", trackNumber: 1)
            return AlbumReference(albumID: "al-1", title: "Days Gone By", artistName: "Jay Chou")
        case .onlyStored:
            // Stored long enough ago to be stale, so opening asks again.
            await harness.storeAlbum(
                "al-1",
                title: "Days Gone By",
                songs: Self.serverSongs,
                at: Date().addingTimeInterval(-CatalogCachePolicy.staleAfter - 60),
            )
            return AlbumReference(albumID: "al-1", title: "Days Gone By", artistName: "Jay Chou")
        case .onlySearchStub:
            await harness.storeSearchStub("al-1", title: "Days Gone By")
            return AlbumReference(albumID: "al-1", title: "Days Gone By", artistName: "Jay Chou")
        case .onlySongStubs:
            // What search leaves: songs that name the album, no album row.
            _ = await harness.cache.storeSongStubs(
                [(id: "so-2", number: 2), (id: "so-1", number: 1)].map { song in
                    CatalogSongRecord(songID: song.id, title: song.id, artistName: "陳靜", albumID: "al-1", albumTitle: "Days Gone By", trackNumber: song.number)
                },
                server: harness.key,
                requestedAt: Date(),
            )
            return AlbumReference(albumID: "al-1")
        case .unknownAlbum:
            try await harness.addToLibrary(songID: "local-1", albumID: "unknown", title: "Voice Memo", albumTitle: "Unknown Album")
            return AlbumReference(albumID: "unknown", title: "Unknown Album", artistName: "Jay Chou")
        case .songWithoutAlbumID:
            return AlbumReference(albumID: nil, songID: "so-9", title: "", artistName: "Jay Chou")
        }
    }

    /// Rows shown right after opening, before or without the server.
    private func knownRows(_ kind: AlbumKind) -> [String] {
        switch kind {
        case .fullyDownloaded, .onlyStored, .onlySongStubs: ["so-1", "so-2"]
        case .partlyDownloaded: ["so-1"]
        case .onlySearchStub, .songWithoutAlbumID: []
        case .unknownAlbum: ["local-1"]
        }
    }

    /// Rows once the server answered.
    private func answeredRows(_ kind: AlbumKind) -> [String] {
        switch kind {
        case .fullyDownloaded, .partlyDownloaded, .onlyStored, .onlySearchStub, .onlySongStubs: ["so-1", "so-2"]
        case .unknownAlbum: ["local-1"]
        case .songWithoutAlbumID: ["so-9", "so-10"]
        }
    }

    private func knownTitle(_ kind: AlbumKind) -> String {
        switch kind {
        case .songWithoutAlbumID, .unknownAlbum: String(localized: "Unknown Album")
        default: "Days Gone By"
        }
    }

    @Test(arguments: AlbumKind.allCases, AlbumPageNetwork.allCases)
    func `opening shows what is known, a failed refresh removes nothing, and the page recovers`(
        kind: AlbumKind,
        network: AlbumPageNetwork,
    ) async throws {
        let harness = try LibraryResolverHarness()
        let reference = try await prepare(kind, in: harness)
        harness.setNetwork(network)
        let scheduler = ManualAlbumPageScheduler()
        let model = harness.makeModel(reference, scheduler: scheduler)
        var published: [AlbumPageModel.State] = []
        model.onStateChange = { published.append($0) }
        model.setVisible(true)
        model.start()

        // Opening shows what is known.
        let firstWithData = await waitUntil(timeout: 60) { published.contains { !$0.album.sources.contains(.hints) || !$0.isRefreshing } }
        #expect(firstWithData)
        let known = knownRows(kind)
        if !known.isEmpty {
            let first = try #require(published.first { !$0.album.tracks.isEmpty })
            #expect(first.album.tracks.map(\.songID) == known)
            #expect(first.content == .tracks)
        }

        #expect(await waitUntil(timeout: 60) { !model.state.isRefreshing })
        let settled = model.state

        switch network {
        case .available:
            #expect(settled.album.tracks.map(\.songID) == answeredRows(kind))
            #expect(settled.content == .tracks)
            if kind != .songWithoutAlbumID {
                #expect(settled.album.displayTitle == knownTitle(kind))
            }
        case .absent, .serverUnreachable:
            // A failed refresh removes nothing.
            #expect(settled.album.tracks.map(\.songID) == known)
            for state in published where !known.isEmpty && !state.album.tracks.isEmpty {
                #expect(Set(state.album.tracks.map(\.songID)).isSuperset(of: known))
            }
            #expect(settled.album.displayTitle == knownTitle(kind))
            if kind == .onlySongStubs {
                #expect(settled.album.artistLine == "陳靜")
            }
            if known.isEmpty {
                #expect(settled.content == .message(network == .absent ? .offline : .unreachable))
            } else {
                #expect(settled.content == .tracks)
            }

            // The network returns.
            harness.setNetwork(.available)
            if network == .serverUnreachable {
                // Same path: the back-off retry runs it.
                if !scheduler.pendingDelays.isEmpty {
                    scheduler.fire(scheduler.pendingDelays[0])
                } else {
                    model.retry()
                }
            }
            let recovered = await waitUntil(timeout: 60) {
                model.state.album.tracks.map(\.songID) == answeredRows(kind) && !model.state.isRefreshing
            }
            #expect(recovered, "rows after recovery: \(model.state.album.tracks.map(\.songID))")
            #expect(model.state.content == .tracks)
        }

        // The unknown album never reaches the server.
        if kind == .unknownAlbum {
            #expect(harness.requests.total == 0)
        }
    }

    @Test
    func `a page offline for nothing known retries after 2, 5, 15 and 60 seconds`() async throws {
        let harness = try LibraryResolverHarness()
        let reference = try await prepare(.onlySearchStub, in: harness)
        harness.setNetwork(.serverUnreachable)
        let scheduler = ManualAlbumPageScheduler()
        let model = harness.makeModel(reference, scheduler: scheduler)
        model.setVisible(true)
        model.start()
        #expect(await waitUntil { !model.state.isRefreshing })
        #expect(model.state.content == .message(.unreachable))

        var delays: [TimeInterval] = []
        for _ in 0 ..< 5 {
            let next = try #require(scheduler.pendingDelays.first { $0 != AlbumPageModel.placeholderDelay })
            delays.append(next)
            scheduler.fire(next)
            #expect(await waitUntil { !model.state.isRefreshing && !scheduler.pendingDelays.filter { $0 != AlbumPageModel.placeholderDelay }.isEmpty })
        }
        #expect(delays == [2, 5, 15, 60, 60])
        #expect(harness.requests.count("getAlbum") == 6)
        #expect(model.state.album.title == "Days Gone By")
    }
}
