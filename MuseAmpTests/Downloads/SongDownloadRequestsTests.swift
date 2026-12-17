//
//  SongDownloadRequestsTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing

/// The requests the playlist page and the download App Intents submit,
/// and the songs the download manager would queue.
@MainActor
struct SongDownloadRequestsTests {
    /// A request's fields, comparable.
    private struct Fields: Equatable {
        let trackID: String
        let albumID: String
        let title: String
        let artistName: String
        let albumName: String?
        let artworkURL: URL?

        init(_ request: SongDownloadRequest) {
            trackID = request.trackID
            albumID = request.albumID
            title = request.title
            artistName = request.artistName
            albumName = request.albumName
            artworkURL = request.artworkURL
        }
    }

    @Test
    func `playlist songs keep the album the playlist stored`() async throws {
        let apiClient = try APIClient(baseURL: #require(URL(string: "https://music.example.com/rest")))
        let entries = [
            PlaylistEntry(trackID: "so-1", title: "One", artistName: "Alpha", albumID: "al-1", albumTitle: "First", artworkURL: "https://music.example.com/cover-1.jpg"),
            PlaylistEntry(trackID: "so-2", title: "Two", artistName: "Beta", albumID: "al-2", albumTitle: nil),
        ]

        let requests = await SongDownloadRequests.playlist(entries, apiClient: apiClient)

        let expected = entries.map { entry in
            Fields(entry.downloadRequest(albumID: entry.albumID ?? "", apiBaseURL: apiClient.baseURL))
        }
        #expect(requests.map(Fields.init).sorted { $0.trackID < $1.trackID } == expected)
    }

    @Test
    func `album requests carry what the album page gives each row`() {
        let environment = TestLibrarySandbox().makeEnvironment()
        let apiClient = environment.apiClient
        let serverSong = CatalogSong(
            id: "so-2",
            type: "songs",
            href: nil,
            attributes: CatalogSongAttributes(
                name: "Two",
                artistName: "",
                artwork: Artwork(width: nil, height: nil, url: "https://music.example.com/song-2.jpg"),
            ),
            relationships: nil,
        )
        let album = ResolvedAlbum(
            reference: AlbumReference(albumID: "al-1"),
            albumID: "al-1",
            title: "",
            artistLine: "Alpha",
            artists: [],
            isCompilation: false,
            artwork: .server(coverArtID: "cover-album"),
            year: nil,
            genre: nil,
            tracks: [
                row("so-1", artist: "Guest", artwork: .server(coverArtID: "cover-1")),
                row("so-2", artist: "", catalogSong: serverSong),
                row("so-3", artist: "Alpha"),
            ],
            serverTrackCount: 3,
            serverState: nil,
            availability: .available,
            sources: [.server],
            refresh: .updated,
        )

        let requests = SongDownloadRequests.album(album, apiClient: apiClient)

        let page = album.tracks.map { row in
            AlbumDetailViewController.catalogSong(for: row, album: album, environment: environment)
                .downloadRequest(albumID: album.albumID ?? "", apiClient: apiClient)
        }
        #expect(requests.map(Fields.init) == page.map(Fields.init))
        #expect(requests.map(\.artistName) == ["Guest", "Alpha", "Alpha"])
        #expect(requests.allSatisfy { $0.albumName == String(localized: "Unknown Album") })
    }

    @Test
    func `only songs that are not here or queued would be queued`() async throws {
        let fixture = try await IntentLibraryFixture(tracks: [intentTrack("here", albumID: "al-1")])
        let manager = makeDownloadManager(fixture: fixture, networkMonitor: NetworkMonitor(startsMonitoring: false))

        #expect(!manager.wouldQueue(trackID: "here"))
        #expect(manager.wouldQueue(trackID: "new"))

        let request = PlaylistEntry(trackID: "new", title: "New", artistName: "Alpha", albumID: "al-2")
            .downloadRequest(albumID: "al-2", apiBaseURL: nil)
        #expect(manager.submitRequests([request]).queued == 1)
        #expect(!manager.wouldQueue(trackID: "new"))
    }

    private func row(
        _ songID: String,
        artist: String,
        artwork: ArtworkReference? = nil,
        catalogSong: CatalogSong? = nil,
    ) -> ResolvedAlbumTrack {
        ResolvedAlbumTrack(
            songID: songID,
            occurrence: 0,
            title: songID,
            artistName: artist,
            credits: [],
            discNumber: 1,
            trackNumber: nil,
            durationSeconds: 200,
            isExplicit: false,
            isDownloaded: false,
            artwork: artwork,
            localRecord: nil,
            catalogSong: catalogSong,
        )
    }
}

/// A download manager on the fixture's library, with no download started
/// unless the test's network allows it.
@MainActor
func makeDownloadManager(
    fixture: IntentLibraryFixture,
    networkMonitor: NetworkMonitor,
    apiClient: APIClient? = nil,
) -> DownloadManager {
    let paths = fixture.database.paths
    return DownloadManager(
        paths: paths,
        databaseManager: fixture.manager,
        downloadStore: DownloadStore(database: fixture.database, paths: paths),
        apiClient: apiClient ?? fixture.apiClient,
        lyricsCacheStore: LyricsCacheStore(paths: paths),
        networkMonitor: networkMonitor,
        screenAwakeHandler: { _ in },
    )
}
