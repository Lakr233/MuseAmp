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
        // Enough tasks that a pick in dictionary order cannot pass by chance.
        let trackIDs = (0 ..< 40).map { "held-\($0)" }
        for trackID in trackIDs {
            manager.tasks[trackID] = manager.makeTask(from: makeJob(trackID: trackID), artworkURL: nil, state: .waiting)
        }
        allowOnCellular(Array(trackIDs.dropFirst()), in: manager)

        #expect(manager.tasks[trackIDs[0]]?.state == .waitingForNetwork)
        var started: [String] = []
        while let next = manager.nextStartableTaskID {
            started.append(next)
            manager.tasks[next]?.state = .resolving
        }
        #expect(started == Array(trackIDs.dropFirst()))
    }

    @Test
    func `a download that fails during library ingest keeps no progress`() async throws {
        let (manager, store) = try makeManager()
        let job = makeJob(trackID: "ingest-fails")
        store.upsert(job)
        manager.tasks[job.trackID] = manager.makeTask(from: job, artworkURL: nil, state: .finalizing, progress: 1)

        await manager.completeFinalization(trackID: job.trackID, ingestionError: CocoaError(.fileReadCorruptFile))

        #expect(manager.tasks[job.trackID]?.state == .failed)
        #expect(manager.tasks[job.trackID]?.progress == 0)
        let record = try #require(store.record(trackID: job.trackID))
        #expect(record.status == .failed)
        #expect(record.progress == 0)
    }

    @Test
    func `a failed download draws no progress fill`() {
        #expect(DownloadProgressCell.progressFill(for: makeTask(state: .failed, progress: 1)) == 0)
        #expect(DownloadProgressCell.progressFill(for: makeTask(state: .downloading, progress: 0.4)) == 0.4)
        #expect(DownloadProgressCell.progressFill(for: makeTask(state: .paused, progress: 0.7)) == 0.7)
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

    private func makeTask(state: ActiveDownloadTask.State, progress: Double) -> ActiveDownloadTask {
        ActiveDownloadTask(
            id: "job",
            trackID: "track",
            albumID: "album",
            title: "Track",
            artistName: "Artist",
            albumName: nil,
            artworkURL: nil,
            destinationRelativePath: "album/track.m4a",
            progress: progress,
            speed: 0,
            retryCount: 0,
            state: state,
            queueOrder: 0,
        )
    }
}
