//
//  AlbumMergeTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing

/// Field and row merging for album pages (DATA 11.3, UI 7.4).
struct AlbumMergeTests {
    private let reference = AlbumReference(albumID: "al-1", title: "Days Gone By", artistName: "Jay Chou")

    // MARK: Rows

    @Test
    func `library rows always stay and the server fills the rest in album order`() {
        let library = localAlbum([localTrack("so-2", number: 2)])
        let server = serverAlbum(songs: [("so-1", 1), ("so-2", 2), ("so-3", 3)])
        let album = merge(library: library, server: .answer(server, .complete))

        #expect(album.tracks.map(\.songID) == ["so-1", "so-2", "so-3"])
        #expect(album.tracks.map(\.isDownloaded) == [false, true, false])
        #expect(album.tracks[1].localRecord?.trackID == "so-2")
        #expect(album.downloadedCount == 1)
        // One downloaded row is enough to play.
        #expect(album.isPlayable)
        #expect(album.sources == [.library, .server])
    }

    @Test
    func `a library song the server does not list is still shown`() {
        let library = localAlbum([localTrack("so-1", number: 1), localTrack("bonus", number: 9)])
        let server = serverAlbum(songs: [("so-1", 1), ("so-2", 2)])
        let album = merge(library: library, server: .answer(server, .complete))
        #expect(album.tracks.map(\.songID) == ["so-1", "so-2", "bonus"])
    }

    @Test
    func `an answer without songs removes no library rows`() {
        let library = localAlbum([localTrack("so-1", number: 1)])
        let server = serverAlbum(songs: [])
        let album = merge(library: library, server: .answer(server, ServerAlbumSnapshot.completeness(of: server)))
        #expect(ServerAlbumSnapshot.completeness(of: server) == .stub)
        #expect(album.tracks.map(\.songID) == ["so-1"])
    }

    @Test
    func `not found keeps the downloaded rows and drops the rest`() {
        let library = localAlbum([localTrack("so-1", number: 1)])
        let album = merge(library: library, server: .notFound)
        #expect(album.tracks.map(\.songID) == ["so-1"])
        #expect(album.serverState == .notFound)
        #expect(album.title == "Days Gone By")
    }

    @Test
    func `a song listed twice gets one row per occurrence, the download on the first`() {
        let library = localAlbum([localTrack("so-1", number: 1)])
        let server = serverAlbum(songs: [("so-1", 1), ("so-2", 2), ("so-1", 3)])
        let album = merge(library: library, server: .answer(server, .complete))
        #expect(album.tracks.map(\.id) == ["so-1#0", "so-2#0", "so-1#1"])
        #expect(album.tracks.map(\.isDownloaded) == [true, false, false])
        #expect(Set(album.tracks.map(\.id)).count == album.tracks.count)
    }

    @Test
    func `rows sort by disc, then number, then server order`() {
        let server = serverAlbum(songs: [("b", 2), ("a", 1), ("c", 1)], disc: { $0 == "c" ? 2 : 1 })
        let album = merge(server: .answer(server, .complete))
        #expect(album.tracks.map(\.songID) == ["a", "b", "c"])
    }

    // MARK: Fields

    @Test
    func `library values win and the server only fills gaps`() throws {
        let local = localTrack("so-1", title: "Local Title", artist: "Unknown Artist", number: nil, duration: 0)
        let server = serverAlbum(songs: [("so-1", 4)])
        let album = merge(library: localAlbum([local]), server: .answer(server, .complete))
        let row = try #require(album.tracks.first)
        #expect(row.title == "Local Title")
        #expect(row.trackNumber == 4)
        #expect(row.durationSeconds == 200)
        #expect(row.artistName == "Jay Chou")
        #expect(row.isDownloaded)
    }

    @Test
    func `a placeholder album title never wins, in any language`() {
        for placeholder in ["Unknown Album", "未知专辑", "未知專輯", "unknown album", ""] {
            let library = localAlbum([localTrack("so-1", albumTitle: placeholder)], title: placeholder)
            let server = serverAlbum(name: "Days Gone By", songs: [("so-1", 1)])
            let album = merge(
                reference: AlbumReference(albumID: "al-1", title: placeholder),
                library: library,
                server: .answer(server, .complete),
            )
            #expect(album.title == "Days Gone By", "placeholder \(placeholder)")
        }
        let onlyPlaceholder = merge(
            reference: AlbumReference(albumID: "al-1", title: "Unknown Album"),
            library: localAlbum([localTrack("so-1", albumTitle: "未知专辑")], title: "未知专辑"),
        )
        #expect(onlyPlaceholder.title.isEmpty)
        #expect(onlyPlaceholder.displayTitle == String(localized: "Unknown Album"))
    }

    @Test
    func `the library cover is never replaced by the server's`() {
        let library = localAlbum([localTrack("so-1", artwork: true)], artworkTrackID: "so-1")
        let server = serverAlbum(songs: [("so-1", 1)])
        let album = merge(library: library, server: .answer(server, .complete))
        #expect(album.artwork == .localTrack(trackID: "so-1"))

        let remoteOnly = merge(server: .answer(server, .complete))
        #expect(remoteOnly.artwork == .server(coverArtID: "al-1_cover"))
    }

    @Test
    func `a compilation lists no owners and reads Various Artists`() {
        let server = serverAlbum(artist: "Various Artists", songs: [("so-1", 1)])
        let album = merge(server: .answer(server, .complete))
        #expect(album.isCompilation)
        #expect(album.artists.isEmpty)
        #expect(album.displayArtistLine == AlbumArtistResolver.variousArtistsName)
    }

    @Test
    func `owners keep the server's artist IDs`() {
        let server = serverAlbum(artist: "Jay Chou & Fei Yu-Ching", songs: [("so-1", 1)], artists: [("ar-1", "Jay Chou"), ("ar-2", "Fei Yu-Ching")])
        let album = merge(server: .answer(server, .complete))
        #expect(album.artists.map(\.name) == ["Jay Chou", "Fei Yu-Ching"])
        #expect(album.artists.map(\.serverID) == ["ar-1", "ar-2"])
    }

    @Test
    func `hints alone give the header the opener knew`() {
        let album = merge()
        #expect(album.title == "Days Gone By")
        #expect(album.artistLine == "Jay Chou")
        #expect(album.tracks.isEmpty)
        #expect(album.sources == [.hints])
    }

    // MARK: Stored copies

    @Test
    func `a partial answer keeps stored songs it lacks, and a failure keeps the stored list`() async throws {
        let cache = try TemporaryCatalogCache()
        let stored = await cache.stored(songs: ["so-1", "so-2", "so-3"])
        let partial = serverAlbum(songs: [("so-3", 3)], trackCount: 3)
        #expect(ServerAlbumSnapshot.completeness(of: partial) == .partial)

        let afterPartial = merge(stored: stored, server: .answer(partial, .partial))
        #expect(afterPartial.tracks.map(\.songID) == ["so-1", "so-2", "so-3"])

        let afterFailure = merge(stored: stored, server: nil, refresh: .failed(.unreachable))
        #expect(afterFailure.tracks.map(\.songID) == ["so-1", "so-2", "so-3"])
        #expect(afterFailure.serverState == .present)

        let afterNotFound = merge(stored: stored, server: .notFound)
        #expect(afterNotFound.tracks.isEmpty)
        #expect(afterNotFound.title == "Stored Title")
    }

    // MARK: Helpers

    private func merge(
        reference: AlbumReference? = nil,
        library: LocalAlbumSnapshot? = nil,
        stored: StoredAlbumSnapshot? = nil,
        server: ServerAlbumSnapshot? = nil,
        refresh: CatalogRefreshOutcome? = .updated,
    ) -> ResolvedAlbum {
        AlbumMerge.resolve(
            reference: reference ?? self.reference,
            albumID: "al-1",
            library: library,
            stored: stored,
            server: server,
            availability: .available,
            refresh: refresh,
        )
    }

    private func localAlbum(_ tracks: [AudioTrackRecord], title: String = "Days Gone By", artworkTrackID: String? = nil) -> LocalAlbumSnapshot {
        LocalAlbumSnapshot(
            album: AlbumGroup(
                albumID: "al-1",
                albumTitle: title,
                artistName: "Jay Chou",
                trackCount: tracks.count,
                artworkTrackID: artworkTrackID,
                totalDurationSeconds: 0,
            ),
            tracks: tracks,
            downloadedIDs: Set(tracks.map(\.trackID)),
        )
    }

    private func localTrack(
        _ id: String,
        title: String? = nil,
        artist: String = "Jay Chou",
        albumTitle: String = "Days Gone By",
        number: Int? = 1,
        duration: Double = 200,
        artwork: Bool = false,
    ) -> AudioTrackRecord {
        AudioTrackRecord(
            trackID: id,
            albumID: "al-1",
            fileExtension: "m4a",
            relativePath: "al-1/\(id).m4a",
            fileSizeBytes: 1024,
            fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            durationSeconds: duration,
            title: title ?? id,
            artistName: artist,
            albumTitle: albumTitle,
            albumArtistName: nil,
            trackNumber: number,
            discNumber: 1,
            genreName: nil,
            composerName: nil,
            releaseDate: nil,
            hasEmbeddedLyrics: false,
            hasEmbeddedArtwork: artwork,
            sourceKind: .unknown,
            createdAt: Date(),
            updatedAt: Date(),
        )
    }

    private func serverAlbum(
        name: String = "Days Gone By",
        artist: String = "Jay Chou",
        songs: [(id: String, number: Int)],
        trackCount: Int? = nil,
        artists: [(id: String, name: String)] = [],
        disc: (String) -> Int = { _ in 1 },
    ) -> CatalogAlbum {
        let tracks = songs.map { song in
            CatalogSong(
                id: song.id,
                type: "songs",
                href: nil,
                attributes: CatalogSongAttributes(
                    name: "Server \(song.id)",
                    artistName: artist,
                    albumName: name,
                    durationInMillis: 200_000,
                    trackNumber: song.number,
                    discNumber: disc(song.id),
                ),
                relationships: nil,
            )
        }
        return CatalogAlbum(
            id: "al-1",
            type: "albums",
            href: nil,
            attributes: CatalogAlbumAttributes(
                artistName: artist,
                name: name,
                trackCount: trackCount ?? songs.count,
                artwork: Artwork(width: nil, height: nil, url: nil, coverArtID: "al-1_cover"),
            ),
            relationships: CatalogAlbumRelationships(
                artists: artists.isEmpty ? nil : ResourceList(href: nil, next: nil, data: artists.map { artist in
                    CatalogArtist(id: artist.id, attributes: CatalogArtistAttributes(name: artist.name))
                }),
                tracks: ResourceList(href: nil, next: nil, data: tracks),
            ),
        )
    }
}

/// A catalog cache file of its own, for stored copies.
private final class TemporaryCatalogCache {
    let directory: URL
    let cache: CatalogMetadataCache
    let key = CatalogServerKey(rawValue: String(repeating: "a", count: 64))

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlbumMergeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        cache = CatalogMetadataCache(
            databaseURL: directory.appendingPathComponent("catalog_cache.sqlite"),
            automaticEviction: false,
            protectedIDs: { CatalogProtectedIDs() },
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func stored(songs: [String]) async -> StoredAlbumSnapshot? {
        _ = await cache.storeAlbum(
            CatalogAlbumRecord(albumID: "al-1", title: "Stored Title", artistName: "Jay Chou", coverArtID: "al-1_cover", songCount: songs.count),
            tracks: songs.enumerated().map { index, id in
                CatalogSongRecord(songID: id, title: "Stored \(id)", artistName: "Jay Chou", albumID: "al-1", trackNumber: index + 1)
            },
            server: key,
            requestedAt: Date(),
        )
        return await cache.storedAlbum(id: "al-1", server: key).map(StoredAlbumSnapshot.init)
    }
}
