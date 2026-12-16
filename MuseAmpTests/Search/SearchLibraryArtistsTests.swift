//
//  SearchLibraryArtistsTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// Search finds the artists the kit defines (critique 21): the same rows,
/// names and counts as the Artists list, read through the source the app
/// uses, with compilation labels and Unknown Artist left out.
@Suite(.serialized)
struct SearchLibraryArtistsTests {
    private func track(
        _ trackID: String,
        artist: String,
        album: String,
        albumID: String,
        albumArtist: String? = nil,
    ) -> AudioTrackRecord {
        AudioTrackRecord(
            trackID: trackID,
            albumID: albumID,
            fileExtension: "m4a",
            relativePath: "\(albumID)/\(trackID).m4a",
            fileSizeBytes: 1024,
            fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            durationSeconds: 180,
            title: "Song \(trackID)",
            artistName: artist,
            albumTitle: album,
            albumArtistName: albumArtist,
        )
    }

    private func artistHits(_ results: LocalSearchResults) -> [ArtistSearchHit] {
        results.section(.artists)?.rows.compactMap { row in
            guard case let .artist(hit) = row else { return nil }
            return hit
        } ?? []
    }

    @Test
    func `the app's source gives search the kit's artists`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let manager = database.databaseManager
        let tracks = [
            track("t1", artist: "Alpha", album: "First", albumID: "a1"),
            track("t2", artist: "Alpha", album: "Second", albumID: "a2"),
            track("t3", artist: "Alpha feat. Omega", album: "Second", albumID: "a2", albumArtist: "Alpha"),
            track("t4", artist: "Simon & Garfunkel", album: "Bridge", albumID: "a3"),
            track("t5", artist: "Beta", album: "Hits", albumID: "a4", albumArtist: "Various Artists"),
            track("t6", artist: "", album: "Demos", albumID: "a5"),
        ]
        for item in tracks {
            try await sandbox.ingestTrack(item, into: database)
        }
        try await manager.maintainBrowseIndexIfNeeded()

        let engine = LibrarySearchEngine(source: DatabaseLibrarySearchSource(databaseManager: manager))
        await engine.prepare()
        await waitUntil(engine, is: .ready)

        let listed = try manager.artists(order: .name).rows
        let alphaRow = try #require(listed.first { $0.name == "Alpha" })
        let alpha = try #require(try await artistHits(engine.search(searchQuery("alpha"), scope: .artists)).first)
        #expect(alpha.artist.key == alphaRow.key)
        #expect(alpha.albumCount == alphaRow.albumCount)
        #expect(alpha.songCount == alphaRow.songCount)
        #expect(alpha.albumCount == 2)

        // A guest has no row in Artists and is still found.
        let omega = try await artistHits(engine.search(searchQuery("omega"), scope: .artists))
        #expect(omega.map(\.artist.name) == ["Omega"])
        #expect(!listed.contains { $0.name == "Omega" })
        #expect(omega.first?.songCount == 1)

        // A pair with no solo credits stays whole.
        let simon = try await artistHits(engine.search(searchQuery("simon"), scope: .artists))
        #expect(simon.map(\.artist.name) == ["Simon & Garfunkel"])

        // Labels and the unknown artist are no performers.
        #expect(try await artistHits(engine.search(searchQuery("various"), scope: .artists)).isEmpty)
        let unknown = String(localized: "Unknown Artist")
        #expect(try await artistHits(engine.search(searchQuery(unknown), scope: .artists)).isEmpty)
    }
}
