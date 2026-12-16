import Combine
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

@Suite(.serialized)
@MainActor
struct DownloadManagerQueueTests {
    /// Lives as long as the test: the sandbox deletes its folder when released.
    private let sandbox = TestLibrarySandbox()

    @Test
    func `waiting downloads start in the order they were queued`() throws {
        let (manager, _) = try makeManager()
        let trackIDs = (0 ..< 40).map { "queued-\($0)" }
        for trackID in trackIDs {
            manager.tasks[trackID] = manager.makeTask(from: makeJob(trackID: trackID), artworkURL: nil, state: .waiting)
        }
        allowOnCellular(trackIDs, in: manager)

        var started: [String] = []
        while let next = manager.nextStartableTaskID {
            started.append(next)
            manager.tasks[next]?.state = .resolving
        }

        #expect(started == trackIDs)
    }

    @Test
    func `a download the network holds back does not delay the ones after it`() throws {
        let (manager, _) = try makeManager()
        let trackIDs = (0 ..< 3).map { "held-\($0)" }
        for trackID in trackIDs {
            manager.tasks[trackID] = manager.makeTask(from: makeJob(trackID: trackID), artworkURL: nil, state: .waiting)
        }
        allowOnCellular(Array(trackIDs.dropFirst()), in: manager)

        #expect(manager.tasks[trackIDs[0]]?.state == .waitingForNetwork)
        #expect(manager.nextStartableTaskID == trackIDs[1])
    }

    // MARK: - Helpers

    private func makeManager() throws -> (DownloadManager, DownloadStore) {
        let database = try sandbox.makeDatabase()
        let paths = database.paths
        let store = DownloadStore(database: database, paths: paths)
        let apiClient = try APIClient(baseURL: #require(URL(string: "https://example.com")))
        let manager = DownloadManager(
            paths: paths,
            databaseManager: database.databaseManager,
            downloadStore: store,
            apiClient: apiClient,
            lyricsCacheStore: LyricsCacheStore(paths: paths),
            networkMonitor: NetworkMonitor(),
            screenAwakeHandler: { _ in },
        )
        return (manager, store)
    }

    /// Puts the manager on a cellular connection where only `trackIDs` may
    /// download. Nothing starts: a switch to cellular only holds tasks back,
    /// and the test never yields, so the real network monitor cannot report
    /// Wi-Fi in between.
    private func allowOnCellular(_ trackIDs: [String], in manager: DownloadManager) {
        manager.cellularAllowedTrackIDs = Set(trackIDs)
        manager.networkMonitor.connectionTypePublisher.send(.cellular)
    }

    private func makeJob(trackID: String) -> DownloadJob {
        DownloadJob(
            jobID: "job-\(trackID)",
            trackID: trackID,
            albumID: "album",
            targetRelativePath: "album/\(trackID).m4a",
            title: trackID,
            artistName: "Artist",
            status: .queued,
            progress: 0,
        )
    }

}
