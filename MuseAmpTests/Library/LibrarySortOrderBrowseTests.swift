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
    func `lists load from the kit in the preference's order`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let manager = database.databaseManager
        for (index, title) in ["beta", "Alpha", "gamma"].enumerated() {
            var track = makeMockTrack(trackID: "t\(index)", relativePath: "a\(index)/t\(index).m4a", title: title)
            track = AudioTrackRecord(
                trackID: track.trackID,
                albumID: "album-\(index)",
                fileExtension: track.fileExtension,
                relativePath: track.relativePath,
                fileSizeBytes: track.fileSizeBytes,
                fileModifiedAt: track.fileModifiedAt,
                durationSeconds: Double(100 + index * 50),
                title: title,
                artistName: "Artist",
                albumTitle: "Album \(title)",
                albumArtistName: nil,
                trackNumber: 1,
                discNumber: 1,
                genreName: nil,
                composerName: nil,
                releaseDate: nil,
                hasEmbeddedLyrics: false,
                hasEmbeddedArtwork: false,
                sourceKind: .unknown,
                createdAt: track.createdAt,
                updatedAt: track.updatedAt,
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
