//
//  LibraryChange.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// One batch of committed library writes, delivered by
/// `DatabaseManager.changes`.
///
/// Writes are coalesced at the source: the first write after a quiet period
/// schedules a delivery 250 ms later, batch commands (`removeTracks`,
/// rebuild, tag backfill, `deletePlaylists`, `addPlaylistEntries`,
/// `insertPlaylistEntries`, `replacePlaylistEntries`) deliver when they
/// finish, and
/// `DatabaseManager.withChangeBatch` holds deliveries until its body returns
/// (at most 2 s at a time).
///
/// The three track sets are disjoint. A track deleted and written again in
/// the same batch is reported as updated; a track inserted and deleted in
/// the same batch is reported as deleted. Treat inserted and updated alike as
/// "read this row again".
public struct LibraryChange: Sendable, Hashable {
    public var insertedTrackIDs: Set<String>
    public var updatedTrackIDs: Set<String>
    public var deletedTrackIDs: Set<String>
    /// Albums whose tracks changed, including an album a track left and an
    /// album that lost its last track.
    public var albumIDs: Set<String>
    /// Artist rows that changed. The index has no artist rows yet, so this
    /// stays empty until the browse index lands; until then a consumer that
    /// groups by artist treats `touchesTracks` as a change to every artist.
    public var artistKeys: Set<String>
    public var artworkTrackIDs: Set<String>
    public var lyricsTrackIDs: Set<String>
    public var playlistIDs: Set<UUID>
    /// The whole index, and the artwork and lyrics caches with it, may have
    /// changed (a rebuild). Re-read everything.
    public var isFullReload: Bool
    /// The kit's write counter when this batch was delivered. Compare with
    /// `DatabaseManager.changeGeneration` read before a query to drop results
    /// that are older than a change already applied.
    public let generation: UInt64

    public init(
        insertedTrackIDs: Set<String> = [],
        updatedTrackIDs: Set<String> = [],
        deletedTrackIDs: Set<String> = [],
        albumIDs: Set<String> = [],
        artistKeys: Set<String> = [],
        artworkTrackIDs: Set<String> = [],
        lyricsTrackIDs: Set<String> = [],
        playlistIDs: Set<UUID> = [],
        isFullReload: Bool = false,
        generation: UInt64 = 0,
    ) {
        self.insertedTrackIDs = insertedTrackIDs
        self.updatedTrackIDs = updatedTrackIDs
        self.deletedTrackIDs = deletedTrackIDs
        self.albumIDs = albumIDs
        self.artistKeys = artistKeys
        self.artworkTrackIDs = artworkTrackIDs
        self.lyricsTrackIDs = lyricsTrackIDs
        self.playlistIDs = playlistIDs
        self.isFullReload = isFullReload
        self.generation = generation
    }

    /// Track rows were inserted, updated or deleted, or the whole index may
    /// have changed.
    public var touchesTracks: Bool {
        isFullReload || !insertedTrackIDs.isEmpty || !updatedTrackIDs.isEmpty || !deletedTrackIDs.isEmpty
    }

    /// Every track ID this batch inserted, updated or deleted.
    public var changedTrackIDs: Set<String> {
        insertedTrackIDs.union(updatedTrackIDs).union(deletedTrackIDs)
    }
}

extension LibraryChange {
    /// The mutable part of a batch while it is being collected.
    struct Pending: Equatable {
        var insertedTrackIDs: Set<String> = []
        var updatedTrackIDs: Set<String> = []
        var deletedTrackIDs: Set<String> = []
        var albumIDs: Set<String> = []
        var artistKeys: Set<String> = []
        var artworkTrackIDs: Set<String> = []
        var lyricsTrackIDs: Set<String> = []
        var playlistIDs: Set<UUID> = []
        var isFullReload = false

        mutating func insertTracks(_ trackIDs: some Sequence<String>) {
            for trackID in trackIDs {
                if deletedTrackIDs.remove(trackID) != nil {
                    updatedTrackIDs.insert(trackID)
                } else if !updatedTrackIDs.contains(trackID) {
                    insertedTrackIDs.insert(trackID)
                }
            }
        }

        mutating func updateTracks(_ trackIDs: some Sequence<String>) {
            for trackID in trackIDs where !insertedTrackIDs.contains(trackID) {
                deletedTrackIDs.remove(trackID)
                updatedTrackIDs.insert(trackID)
            }
        }

        mutating func deleteTracks(_ trackIDs: some Sequence<String>) {
            for trackID in trackIDs {
                insertedTrackIDs.remove(trackID)
                updatedTrackIDs.remove(trackID)
                deletedTrackIDs.insert(trackID)
            }
        }

        func makeChange(generation: UInt64) -> LibraryChange {
            LibraryChange(
                insertedTrackIDs: insertedTrackIDs,
                updatedTrackIDs: updatedTrackIDs,
                deletedTrackIDs: deletedTrackIDs,
                albumIDs: albumIDs,
                artistKeys: artistKeys,
                artworkTrackIDs: artworkTrackIDs,
                lyricsTrackIDs: lyricsTrackIDs,
                playlistIDs: playlistIDs,
                isFullReload: isFullReload,
                generation: generation,
            )
        }
    }
}
