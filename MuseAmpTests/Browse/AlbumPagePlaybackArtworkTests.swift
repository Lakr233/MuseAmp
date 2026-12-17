//
//  AlbumPagePlaybackArtworkTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

/// Playback started from an album page shows the cover of imported songs,
/// as from every other list, while nothing the page saves stores the file
/// URL of that cover.
///
/// The page is opened as the app opens it: the real page model reads an
/// album imported into a real library database, with no server configured.
@MainActor
struct AlbumPagePlaybackArtworkTests {
    @Test
    func `imported songs play from the album page with their cover, and a playlist saved from it stores no file URL`() async throws {
        let sandbox = TestLibrarySandbox()
        // As the app imports a file with an embedded cover: the cover goes
        // to the artwork cache.
        let database = try sandbox.makeDatabase { url in
            AudioFileInspection(
                metadata: ImportedTrackMetadata(
                    trackID: url.deletingPathExtension().lastPathComponent,
                    albumID: "album-1",
                    title: "",
                    artistName: "",
                    albumTitle: "",
                    sourceKind: .unknown,
                ),
                embeddedArtwork: Data([0xFF, 0xD8, 0xFF, 0xE0]),
            )
        }
        let environment = AppEnvironment(databaseManager: database.databaseManager)
        let songIDs = ["so-imported-1", "so-imported-2"]
        for songID in songIDs {
            try await sandbox.ingestTrack(
                makeMockTrack(trackID: songID, relativePath: "Artist/Album/\(songID).m4a", title: songID),
                into: environment.libraryDatabase,
            )
            let cover = environment.paths.artworkCacheURL(for: songID)
            try #require(FileManager.default.fileExists(atPath: cover.path))
        }

        let page = AlbumDetailViewController(
            reference: AlbumReference(albumID: "album-1", title: "Album", artistName: "Artist"),
            environment: environment,
        )
        page.loadViewIfNeeded()
        await waitUntil("the page shows the imported songs") { Set(page.tracks.map(\.id)) == Set(songIDs) }
        // The page's songs carry no device cover, so nothing saved from
        // them can store its file URL.
        #expect(page.tracks.allSatisfy { $0.attributes.artwork == nil })

        // Play and Shuffle (and Play Next, Add to Queue on the album menu).
        let played = page.menus.playableTracks(for: page.albumSongs())
        #expect(played.count == songIDs.count)
        for track in played {
            #expect(track.artworkURL == environment.paths.artworkCacheURL(for: track.id), "\(track.id)")
        }
        // A row tap, and a row's menu with the album queue behind it.
        let tapped = try #require(page.albumSongs().last)
        #expect(page.menus.playbackTrack(for: tapped).artworkURL == environment.paths.artworkCacheURL(for: tapped.trackID))
        // A downloaded row brings its file to the host.
        #expect(page.albumSongs().allSatisfy { $0.relativePath != nil })
        #expect(
            page.albumSongs().map { page.menus.playbackTrack(for: $0) }.map(\.artworkURL)
                == page.tracks.map { environment.paths.artworkCacheURL(for: $0.id) },
        )

        // Save as Playlist, read back from the database.
        page.menus.saveAsPlaylist(page.albumSongs(), name: page.album.attributes.name)
        let saved = try #require(
            PlaylistStore(database: environment.libraryDatabase).playlists.first { $0.name == page.album.attributes.name },
        )
        #expect(Set(saved.songs.map(\.trackID)) == Set(songIDs))
        #expect(saved.songs.allSatisfy { $0.artworkURL == nil }, "stored: \(saved.songs.map(\.artworkURL))")
        withExtendedLifetime(sandbox) {}
    }
}
