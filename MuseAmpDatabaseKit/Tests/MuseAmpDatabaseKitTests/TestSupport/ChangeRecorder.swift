//
//  ChangeRecorder.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

@preconcurrency import Combine
import Foundation
@testable import MuseAmpDatabaseKit

/// Collects the change batches and raw events a manager delivers.
final class ChangeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedChanges: [LibraryChange] = []
    private var storedEvents: [LibraryEvent] = []
    private var cancellables: Set<AnyCancellable> = []

    init(_ manager: DatabaseManager) {
        manager.changes
            .sink { [weak self] change in
                self?.lock.withLock { self?.storedChanges.append(change) }
            }
            .store(in: &cancellables)
        manager.events
            .sink { [weak self] event in
                self?.lock.withLock { self?.storedEvents.append(event) }
            }
            .store(in: &cancellables)
    }

    var changes: [LibraryChange] {
        lock.withLock { storedChanges }
    }

    var events: [LibraryEvent] {
        lock.withLock { storedEvents }
    }

    /// Waits until at least `count` batches arrived, or the timeout passed.
    @discardableResult
    func waitForChanges(count: Int, timeout: Duration = .seconds(5)) async -> [LibraryChange] {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while changes.count < count, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return changes
    }

    /// The union of every batch so far.
    var merged: LibraryChange.Pending {
        var result = LibraryChange.Pending()
        for change in changes {
            result.insertTracks(change.insertedTrackIDs)
            result.updateTracks(change.updatedTrackIDs)
            result.deleteTracks(change.deletedTrackIDs)
            result.albumIDs.formUnion(change.albumIDs)
            result.artworkTrackIDs.formUnion(change.artworkTrackIDs)
            result.lyricsTrackIDs.formUnion(change.lyricsTrackIDs)
            result.playlistIDs.formUnion(change.playlistIDs)
            result.isFullReload = result.isFullReload || change.isFullReload
        }
        return result
    }
}

extension DatabaseIntegrityFixture {
    /// Ingests a fixture file as `trackID` in `albumID`.
    @discardableResult
    func ingest(trackID: String, albumID: String, into manager: DatabaseManager) async throws -> AudioTrackRecord {
        let url = try createIncomingAudioFile(name: "\(trackID).m4a")
        let metadata = ImportedTrackMetadata(
            trackID: trackID,
            albumID: albumID,
            title: "Title \(trackID)",
            artistName: "Artist \(albumID)",
            albumTitle: "Album \(albumID)",
            sourceKind: .downloaded,
        )
        let result = try await manager.send(.ingestAudioFile(url: url, metadata: metadata))
        guard case let .ingestedTrack(record) = result else {
            throw CocoaError(.featureUnsupported)
        }
        return record
    }
}

extension DatabaseManager {
    func makeTestPlaylist(named name: String) throws -> Playlist {
        guard case let .createdPlaylist(playlist) = try sendSynchronously(.createPlaylist(name: name)) else {
            throw CocoaError(.featureUnsupported)
        }
        return playlist
    }
}
