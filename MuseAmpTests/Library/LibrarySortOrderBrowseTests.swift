//
//  LibrarySortOrderBrowseTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

@Suite(.serialized)
struct LibrarySortOrderBrowseTests {
    @Test
    func `a saved Recently Modified choice reads as Recently Added`() {
        #expect(LibrarySongSortOption(rawValue: "recentlyModified") == .recentlyAdded)
        #expect(LibraryAlbumSortOption(rawValue: "recentlyModified") == .recentlyAdded)
        #expect(LibrarySongSortOption.recentlyAdded.browseOrder == .recentlyAdded)
        #expect(LibraryAlbumSortOption.recentlyAdded.browseOrder == .recentlyAdded)
        #expect(LibrarySongSortOption.recentlyPlayed.browseOrder == nil)
        #expect(LibraryAlbumSortOption.album.browseOrder == .title)
    }

    @Test
    func `the launch pass both apps start rebuilds a recovered index`() async throws {
        let sandbox = TestLibrarySandbox()
        let paths = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try paths.ensureDirectoriesExist()
        // Not a database: bootstrap sets it aside and marks a new index for
        // a rebuild, which only this pass runs.
        try Data(repeating: 0x5A, count: 8192).write(to: paths.indexDatabaseURL)
        let database = try sandbox.makeDatabase()
        let manager = database.databaseManager
        #expect(manager.recoveryReport.indexRecreated)
        #expect(manager.browseIndexState != .ready)

        await database.startBrowseIndexMaintenance().value
        #expect(manager.browseIndexState == .ready)
    }

    @Test
    func `lists load from the kit in the preference's order`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let manager = database.databaseManager
        for (index, title) in ["beta", "Alpha", "gamma"].enumerated() {
            let track = AudioTrackRecord(
                trackID: "t\(index)",
                albumID: "album-\(index)",
                fileExtension: "m4a",
                relativePath: "a\(index)/t\(index).m4a",
                fileSizeBytes: 1024,
                fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
                durationSeconds: Double(100 + index * 50),
                title: title,
                artistName: "Artist",
                albumTitle: "Album \(title)",
                createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)),
            )
            try await sandbox.ingestTrack(track, into: database)
        }
        try await manager.maintainBrowseIndexIfNeeded()

        let byTitle = try LibrarySortOrder.loadSongs(from: manager, by: .title, trackLastPlayedDates: [:]).rows
        #expect(byTitle.map(\.title) == ["Alpha", "beta", "gamma"])
        let byDuration = try LibrarySortOrder.loadSongs(from: manager, by: .duration, trackLastPlayedDates: [:]).rows
        #expect(byDuration.map(\.trackID) == ["t2", "t1", "t0"])
        let played = try LibrarySortOrder.loadSongs(
            from: manager,
            by: .recentlyPlayed,
            trackLastPlayedDates: ["t2": Date(timeIntervalSince1970: 10)],
        )
        #expect(played.sections.isEmpty)
        #expect(played.rows.map(\.trackID) == ["t2", "t1", "t0"])

        let albums = try LibrarySortOrder.loadAlbums(from: manager, by: .album, albumLastPlayedDates: [:]).rows
        #expect(albums.map(\.albumTitle) == ["Album Alpha", "Album beta", "Album gamma"])
        let recent = try LibrarySortOrder.loadAlbums(from: manager, by: .recentlyAdded, albumLastPlayedDates: [:]).rows
        #expect(recent.map(\.albumID) == ["album-2", "album-1", "album-0"])
    }
}
