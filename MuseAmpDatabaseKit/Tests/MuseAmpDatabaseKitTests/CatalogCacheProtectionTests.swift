//
//  CatalogCacheProtectionTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing

@Suite(.serialized)
struct CatalogCacheProtectionTests {
    @Test
    func `the manager's cache lives next to the library databases and protects what the device holds`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        for index in 0 ..< 3 {
            _ = try fixture.createLibraryAudioFile(relativePath: "local-album/t\(index).m4a")
        }
        let manager = await fixture.makeManager()
        #expect(manager.catalogProtectedIDs() == nil)
        #expect(manager.catalogCache.databaseURL == manager.paths.databaseDirectory.appendingPathComponent("catalog_cache.sqlite"))
        #expect(manager.catalogCache.databaseURL.path.contains("/Caches/") == false)

        try await manager.initialize()
        _ = try await manager.send(.rebuildIndex(pruneInvalidFiles: false))
        let created = try await manager.send(.createPlaylist(name: "Mix"))
        guard case let .createdPlaylist(playlist) = created else {
            Issue.record("expected a playlist")
            return
        }
        _ = try await manager.send(.addPlaylistEntry(
            PlaylistEntry(trackID: "server-song", title: "Server Song", artistName: "A", albumID: "server-album"),
            playlistID: playlist.id,
        ))

        let protected = try #require(manager.catalogProtectedIDs())
        #expect(protected.songIDs.isSuperset(of: ["t0", "t1", "t2", "server-song"]))
        #expect(protected.albumIDs.isSuperset(of: ["local-album", "server-album"]))

        // The manager's own cache uses these when it evicts.
        let server = CatalogServerKey(rawValue: "s")
        await manager.catalogCache.storeAlbumStubs([CatalogAlbumRecord(albumID: "server-album", title: "Kept", artistName: "A")], server: server, requestedAt: Date())
        await manager.catalogCache.storeAlbumStubs([CatalogAlbumRecord(albumID: "stranger", title: "Gone", artistName: "B")], server: server, requestedAt: Date())
        let db = manager.catalogCache
        await db.evictIfNeeded()
        #expect(await db.album(id: "server-album", server: server) != nil)
        #expect(FileManager.default.fileExists(atPath: db.databaseURL.path))
    }
}
