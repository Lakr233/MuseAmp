//
//  PlaylistRefreshTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing

@MainActor
struct PlaylistRefreshTests {
    @Test
    func `refresh asks for every song once and keeps entries without an answer`() async throws {
        let sandbox = TestLibrarySandbox()
        let store = try PlaylistStore(database: sandbox.makeDatabase())
        let playlist = store.importPlaylist(
            name: "Road Trip",
            entries: [
                PlaylistEntry(trackID: "so-1", title: "Old Title", artistName: "Jay Chou", albumTitle: "Days Gone By"),
                PlaylistEntry(trackID: "so-2", title: "Kept", artistName: "Jay Chou", albumTitle: "Days Gone By"),
            ],
        )

        var asked: [[String]] = []
        let updated = await store.refreshSongs(in: playlist.id) { ids in
            asked.append(ids)
            return [
                "so-1": CatalogSong(
                    id: "so-1",
                    type: "songs",
                    href: nil,
                    attributes: CatalogSongAttributes(name: "New Title", artistName: "Jay Chou", albumName: ""),
                    relationships: nil,
                ),
            ]
        }

        #expect(asked == [["so-1", "so-2"]])
        #expect(updated == 1)
        let songs = try #require(store.playlist(for: playlist.id)?.songs)
        #expect(songs.map(\.title) == ["New Title", "Kept"])
        // An empty album title in the answer keeps the stored one.
        #expect(songs.first?.albumTitle == "Days Gone By")
    }
}
