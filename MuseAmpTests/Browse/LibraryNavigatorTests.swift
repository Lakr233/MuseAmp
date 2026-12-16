//
//  LibraryNavigatorTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing
import UIKit

@MainActor
struct LibraryNavigatorTests {
    @Test
    func `every entry names the same album with the same reference`() {
        let catalogAlbum = CatalogAlbum(
            id: "al-1",
            type: "albums",
            href: nil,
            attributes: CatalogAlbumAttributes(artistName: "Jay Chou", name: "Days Gone By"),
            relationships: nil,
        )
        let catalogSong = CatalogSong(
            id: "so-1",
            type: "songs",
            href: nil,
            attributes: CatalogSongAttributes(name: "Shi Fen", artistName: "Jay Chou", albumName: "Days Gone By"),
            relationships: CatalogSongRelationships(albums: ResourceList(href: nil, next: nil, data: [catalogAlbum])),
        )
        let group = AlbumGroup(albumID: "al-1", albumTitle: "Days Gone By", artistName: "Jay Chou", trackCount: 1, totalDurationSeconds: 200)
        var track = makeMockTrack(trackID: "so-1")
        track = AudioTrackRecord(
            trackID: track.trackID, albumID: "al-1", fileExtension: track.fileExtension, relativePath: track.relativePath,
            fileSizeBytes: track.fileSizeBytes, fileModifiedAt: track.fileModifiedAt, durationSeconds: track.durationSeconds,
            title: track.title, artistName: track.artistName, albumTitle: track.albumTitle, albumArtistName: track.albumArtistName,
            trackNumber: track.trackNumber, discNumber: track.discNumber, genreName: track.genreName, composerName: track.composerName,
            releaseDate: track.releaseDate, hasEmbeddedLyrics: track.hasEmbeddedLyrics, hasEmbeddedArtwork: track.hasEmbeddedArtwork,
            sourceKind: track.sourceKind, createdAt: track.createdAt, updatedAt: track.updatedAt,
        )
        let entry = PlaylistEntry(trackID: "so-1", title: "Shi Fen", artistName: "Jay Chou", albumID: "al-1", albumTitle: "Days Gone By")
        let playing = PlaybackTrack(id: "so-1", title: "Shi Fen", artistName: "Jay Chou", albumName: "Days Gone By", albumID: "al-1")

        let references = [
            AlbumReference(album: catalogAlbum),
            AlbumReference(song: catalogSong),
            AlbumReference(album: group),
            AlbumReference(track: track),
            AlbumReference(entry: entry),
            AlbumReference(playbackTrack: playing),
        ]
        #expect(Set(references).count == 1)
        #expect(references.allSatisfy { $0.identity == "album:al-1" })
        // Opened from a song, the song is highlighted.
        #expect(AlbumReference(song: catalogSong).highlightSongIDs == ["so-1"])
        #expect(AlbumReference(entry: entry).highlightSongIDs == ["so-1"])
        // Without an album ID the song names the page.
        #expect(AlbumReference(albumID: "", songID: "so-1").identity == "song:so-1")
        #expect(!AlbumReference(albumID: nil, songID: nil).isOpenable)
        #expect(AlbumReference(albumID: "unknown").isLocalOnly)
    }

    @Test
    func `opening the album on top highlights instead of pushing a copy`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        let navigator = LibraryNavigator(environment: environment, viewController: root)

        navigator.open(.album(AlbumReference(albumID: "al-1", title: "Days Gone By")), animated: false)
        #expect(navigation.viewControllers.count == 2)
        let page = try #require(navigation.topViewController as? AlbumDetailViewController)

        navigator.open(.album(AlbumReference(albumID: "al-1", songID: "so-2")), animated: false)
        #expect(navigation.viewControllers.count == 2)
        #expect(navigation.topViewController === page)
        #expect(page.highlightSongIDs == ["so-2"])

        navigator.open(.album(AlbumReference(albumID: "al-2")), animated: false)
        #expect(navigation.viewControllers.count == 3)

        navigator.open(.album(AlbumReference(albumID: nil, songID: nil)), animated: false)
        #expect(navigation.viewControllers.count == 3)
    }

    @Test
    func `pages opened from Now Playing use the visible stack`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let navigation = UINavigationController(rootViewController: UIViewController())
        let playing = PlaybackTrack(id: "so-1", title: "Shi Fen", artistName: "Jay Chou", albumName: "Days Gone By", albumID: "al-1")

        LibraryNavigator.open(.album(AlbumReference(playbackTrack: playing)), in: navigation, environment: environment, animated: false)
        LibraryNavigator.open(.album(AlbumReference(playbackTrack: playing)), in: navigation, environment: environment, animated: false)
        #expect(navigation.viewControllers.count == 2)
        let page = try #require(navigation.topViewController as? AlbumDetailViewController)
        #expect(page.reference.albumID == "al-1")
        #expect(page.highlightSongIDs == ["so-1"])
    }
}
