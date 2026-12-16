//
//  SearchOfflineTests.swift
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

/// Owner requirement 3, through the real parts: the app's `SearchSession`
/// on a real library database, the real catalog store behind
/// `CatalogMetadataSearchCache`, a real `APIClient` against a stub server
/// and the shared `ServerAvailabilityMonitor`. With no network, or with the
/// server stopped, a query shows what the device knows with a quiet
/// notice, and every result opens its album page.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
final class SearchOfflineTests {
    private let harness: LibraryResolverHarness
    private let historyKey = "SearchOfflineTests-\(UUID().uuidString)"
    private var engine: LibrarySearchEngine?

    init() throws {
        harness = try LibraryResolverHarness()
        harness.searchResult = [
            "song": [
                [
                    "id": "srv-song-1", "title": "夜空中的灯火", "artist": "Far Band", "artistId": "ar-far",
                    "album": "夜空中的灯火", "albumId": "srv-album-1", "coverArt": "srv-album-1_cover",
                    "track": 1, "duration": 210,
                ],
            ],
            "album": [
                [
                    "id": "srv-album-1", "name": "夜空中的灯火", "artist": "Far Band", "artistId": "ar-far",
                    "coverArt": "srv-album-1_cover", "songCount": 9,
                ],
            ],
            "artist": [],
        ]
    }

    deinit {
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    private func makeSession() async -> SearchSession {
        let engine = LibrarySearchEngine(source: DatabaseLibrarySearchSource(databaseManager: harness.library.databaseManager))
        await engine.prepare()
        await waitUntil(engine, is: .ready)
        self.engine = engine
        let key = harness.key
        return SearchSession(
            engine: engine,
            client: harness.client,
            serverKey: { key },
            availability: harness.monitor,
            history: SearchHistoryStore(key: historyKey),
            catalogCache: CatalogMetadataSearchCache(cache: harness.cache, apiClient: harness.client),
            notificationCenter: NotificationCenter(),
            serverDelay: .milliseconds(10),
        )
    }

    private func addLocalSong() async throws -> AudioTrackRecord {
        try await harness.addToLibrary(
            songID: "local-1",
            albumID: "local-album-1",
            title: "灯火阑珊",
            albumTitle: "城市夜行",
            artistName: "Near Band",
            trackNumber: 1,
        )
    }

    /// Searches once while the server answers, so its rows are stored.
    private func searchOnline(_ session: SearchSession) async {
        harness.setNetwork(.available)
        session.updateText("灯火", isComposing: false)
        #expect(await eventually {
            session.state.activity == .none && session.state.sections.contains { $0.kind == .serverAlbums }
        })
        #expect(await eventually {
            await !self.harness.cache.searchCandidates(terms: ["灯火"], server: self.harness.key, limitPerKind: 5).albums.isEmpty
        })
        session.clear()
    }

    private func rows(_ session: SearchSession, _ kind: SearchSectionKind) -> [SearchRow] {
        session.state.sections.first { $0.kind == kind }?.rows ?? []
    }

    private func settledPage(_ reference: AlbumReference) async -> AlbumPageModel.State {
        let model = harness.makeModel(reference, scheduler: ManualAlbumPageScheduler())
        model.setVisible(true)
        model.start()
        _ = await waitUntil { !model.state.isRefreshing }
        return model.state
    }

    // MARK: Server stopped

    @Test
    func `with the server stopped, stored rows show with a quiet notice and open their album`() async throws {
        _ = try await addLocalSong()
        let session = await makeSession()
        await searchOnline(session)

        harness.setNetwork(.serverUnreachable)
        // Traditional script: the stored rows were found in Simplified.
        session.updateText("燈火", isComposing: false)
        #expect(await eventually { session.state.activity == .serverFailed })
        #expect(await eventually { !self.rows(session, .serverAlbums).isEmpty })

        // Local rows first, stored server rows after them, one status row.
        let kinds = session.state.sections.map(\.kind)
        #expect(kinds.first == .songs)
        #expect(kinds.contains(.serverSongs))
        #expect(kinds.last == .serverAlbums || kinds.last == .serverSongs)
        #expect(session.state.activity.message == String(localized: "Can't Reach Server"))
        #expect(harness.monitor.availability == .unreachable)

        // The stored album opens with its header and the song search
        // stored with it.
        guard case let .serverAlbum(albumHit) = rows(session, .serverAlbums).first else {
            Issue.record("no stored album row")
            return
        }
        let albumPage = await settledPage(AlbumReference(album: albumHit.album))
        #expect(albumPage.album.displayTitle == "夜空中的灯火")
        #expect(albumPage.album.albumID == "srv-album-1")
        #expect(albumPage.album.tracks.map(\.songID) == ["srv-song-1"])
        #expect(albumPage.content == .tracks)

        // The stored song opens the same album.
        guard case let .serverSong(songHit) = rows(session, .serverSongs).first else {
            Issue.record("no stored song row")
            return
        }
        let songReference = AlbumReference(song: songHit.song)
        #expect(songReference.albumID == "srv-album-1")
        let songPage = await settledPage(songReference)
        #expect(songPage.album.displayTitle == "夜空中的灯火")
        #expect(songPage.album.reference.highlightSongIDs == ["srv-song-1"])
    }

    @Test
    func `the server coming back elsewhere runs a failed search again`() async {
        let session = await makeSession()
        harness.setNetwork(.serverUnreachable)
        session.updateText("灯火", isComposing: false)
        #expect(await eventually { session.state.activity == .serverFailed })
        #expect(harness.monitor.availability == .unreachable)

        // An album page reaches the server again.
        harness.behaviour = .answering
        harness.monitor.reportAnswer()
        #expect(await eventually {
            session.state.activity == .none && !self.rows(session, .serverAlbums).isEmpty
        })
    }

    // MARK: No network

    @Test
    func `with no network, local and stored rows show, nothing is sent, and the network back retries`() async throws {
        let local = try await addLocalSong()
        let session = await makeSession()
        await searchOnline(session)
        let sentBefore = harness.requests.count("search3")

        harness.setNetwork(.absent)
        session.updateText("灯火", isComposing: false)
        #expect(await eventually {
            session.state.activity == .offline && !self.rows(session, .serverAlbums).isEmpty
        })
        #expect(rows(session, .songs).map(\.id) == [.song("local-1")])
        #expect(session.state.activity.message == String(localized: "You're Offline"))
        #expect(harness.requests.count("search3") == sentBefore)

        // A local song's album opens from the library.
        let localPage = await settledPage(AlbumReference(track: local))
        #expect(localPage.album.tracks.map(\.songID) == ["local-1"])
        #expect(localPage.content == .tracks)

        // The stored album opens with its header and the song search
        // stored with it.
        guard case let .serverAlbum(albumHit) = rows(session, .serverAlbums).first else {
            Issue.record("no stored album row")
            return
        }
        let albumPage = await settledPage(AlbumReference(album: albumHit.album))
        #expect(albumPage.album.displayTitle == "夜空中的灯火")
        #expect(albumPage.album.tracks.map(\.songID) == ["srv-song-1"])
        #expect(albumPage.content == .tracks)

        harness.setNetwork(.available)
        #expect(await eventually { session.state.activity == .none })
        #expect(harness.requests.count("search3") > sentBefore)
    }

    @Test
    func `the unknown album of imported files is found offline and opens from the library`() async throws {
        try await harness.addToLibrary(
            songID: "memo-1",
            albumID: "unknown",
            title: "灯火 Voice Memo",
            albumTitle: "Unknown Album",
            artistName: "Me",
        )
        let session = await makeSession()
        harness.setNetwork(.absent)
        session.updateText("voice memo", isComposing: false)
        #expect(await eventually { session.state.hasAnswer && !self.rows(session, .songs).isEmpty })
        guard case let .song(hit) = rows(session, .songs).first else {
            Issue.record("no local song row")
            return
        }
        let page = await settledPage(AlbumReference(track: hit.track))
        #expect(page.album.tracks.map(\.songID) == ["memo-1"])
        #expect(page.content == .tracks)
        #expect(harness.requests.total == 0)
    }

    // MARK: Stored text

    @Test
    func `stored rows are found by the engine's folding, in either script`() async throws {
        let session = await makeSession()
        await searchOnline(session)
        let cache = CatalogMetadataSearchCache(cache: harness.cache, apiClient: harness.client)
        for text in ["灯火", "燈火", "夜空中的燈火", "far band"] {
            let found = try await cache.matches(for: #require(SearchQuery(text)), serverKey: harness.key)
            #expect(found.albums.map(\.id) == ["srv-album-1"], "\(text)")
        }
        // Stored rows carry the cover art ID, which the row signs itself.
        let found = try await cache.matches(for: #require(SearchQuery("灯火")), serverKey: harness.key)
        #expect(found.songs.first?.attributes.artwork?.coverArtID == "srv-album-1_cover")
        #expect(found.songs.first?.relationships?.albums?.data.first?.id == "srv-album-1")
    }
}
