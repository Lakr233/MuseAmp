//
//  BatchReadTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing

@Suite(.serialized)
struct BatchReadTests {
    /// 1,200 tracks in 40 albums, indexed through the kit's own rebuild.
    private func makeLibrary(_ fixture: DatabaseIntegrityFixture, count: Int = 1200) async throws -> DatabaseManager {
        for index in 0 ..< count {
            _ = try fixture.createLibraryAudioFile(relativePath: "album\(index % 40)/t\(index).m4a")
        }
        let manager = await fixture.makeManager()
        try await manager.initialize()
        _ = try await manager.send(.rebuildIndex(pruneInvalidFiles: false))
        return manager
    }

    @Test
    func `batch reads by ID match single-row reads past the parameter limit`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = try await makeLibrary(fixture)

        let wanted = (0 ..< 1200).map { "t\($0)" } + ["missing-1", "missing-2", "t5"]
        let byID = try manager.tracks(byIDs: wanted)
        #expect(byID.count == 1200)
        for trackID in wanted {
            #expect(try byID[trackID] == manager.track(trackID: trackID))
        }

        let paths = try manager.relativePaths(forTrackIDs: wanted)
        let allPaths = try manager.allTrackRelativePaths()
        #expect(paths == allPaths)
        #expect(try manager.relativePaths(forTrackIDs: ["t7", "missing"]) == ["t7": "album7/t7.m4a"])
        #expect(try manager.tracks(byIDs: [String]()).isEmpty)

        #expect(try manager.trackCount() == 1200)
        #expect(try manager.allTrackTitles().sorted() == manager.allTracks().map(\.title).sorted())
    }

    @Test
    func `album by ID matches the album list`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = try await makeLibrary(fixture, count: 200)

        let albums = try manager.listAlbums()
        #expect(albums.count == 40)
        for album in albums {
            #expect(try manager.album(albumID: album.albumID) == album)
        }
        #expect(try manager.album(albumID: "no-such-album") == nil)
    }

    @Test
    func `downloaded IDs and storage sizes count only files that exist`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = try await makeLibrary(fixture, count: 50)
        let bytesPerFile = Int64(Data("fixture-audio".utf8).count)
        for trackID in ["t1", "t2", "t3"] {
            let relativePath = try #require(try manager.track(trackID: trackID)?.relativePath)
            try FileManager.default.removeItem(at: fixture.paths.absoluteAudioURL(for: relativePath))
        }

        let candidates = ["t0", "t1", "t2", "t3", "t4", "missing"]
        #expect(try manager.downloadedTrackIDs(among: candidates) == ["t0", "t4"])
        #expect(try manager.storageSize(forTrackIDs: candidates) == 2 * bytesPerFile)
        #expect(try manager.storageSize(forTrackIDs: ["missing"]) == 0)
        #expect(try manager.totalStorageSize() == 47 * bytesPerFile)
    }

    @Test
    func `download job lookup returns the most recent job of a track`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = await fixture.makeManager()
        try await manager.initialize()

        func job(_ trackID: String, updatedAt: TimeInterval) -> DownloadJob {
            DownloadJob(
                trackID: trackID,
                albumID: "album",
                targetRelativePath: "album/\(trackID).m4a",
                title: trackID,
                artistName: "Artist",
                updatedAt: Date(timeIntervalSince1970: updatedAt),
            )
        }
        for index in 0 ..< 20 {
            _ = try manager.sendSynchronously(.upsertDownloadJob(job("track\(index)", updatedAt: 1000 + Double(index))))
        }
        let newer = job("track3", updatedAt: 5000)
        _ = try manager.sendSynchronously(.upsertDownloadJob(newer))

        for trackID in ["track0", "track3", "track19", "missing"] {
            let expected = try manager.allDownloads().first { $0.trackID == trackID }
            #expect(try manager.downloadJob(trackID: trackID) == expected)
        }
        #expect(try manager.downloadJob(trackID: "track3")?.jobID == newer.jobID)
    }

    @Test
    func `removeTracks deletes rows and files of many tracks at once`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = try await makeLibrary(fixture, count: 700)
        let removed = (0 ..< 600).map { "t\($0)" }
        let removedPaths = try manager.relativePaths(forTrackIDs: removed)

        // A row whose file and album folder are already gone is still removed.
        let orphanPath = try #require(try manager.track(trackID: "t699")?.relativePath)
        try FileManager.default.removeItem(
            at: fixture.paths.absoluteAudioURL(for: orphanPath).deletingLastPathComponent(),
        )

        _ = try manager.sendSynchronously(.removeTracks(trackIDs: removed + ["t699", "missing"]))

        let remaining = try Set(manager.allTracks().map(\.trackID))
        // Tracks of the deleted folder outside the list keep their rows.
        #expect(remaining == Set((600 ..< 699).map { "t\($0)" }))
        for relativePath in removedPaths.values {
            #expect(!FileManager.default.fileExists(atPath: fixture.paths.absoluteAudioURL(for: relativePath).path))
        }
    }

    @MainActor
    @Test
    func `read runs off the main thread`() async throws {
        let fixture = try DatabaseIntegrityFixture()
        defer { try? fixture.cleanup() }
        let manager = try await makeLibrary(fixture, count: 10)

        let (count, onMain) = try await manager.read { manager in
            try (manager.trackCount(), Thread.isMainThread)
        }
        #expect(count == 10)
        #expect(!onMain)
    }
}
