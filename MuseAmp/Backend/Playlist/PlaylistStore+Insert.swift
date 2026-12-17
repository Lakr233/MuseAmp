//
//  PlaylistStore+Insert.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

// Drops on the playlist page: songs from outside go in where they were
// dropped, and rows dragged within the page move there.

extension PlaylistStore {
    /// Inserts the songs at `index` in one transaction, each under a new
    /// entry ID, so a song the playlist holds already is added again
    /// (duplicates are allowed). An index out of range is clamped: below
    /// zero inserts first, past the end appends. Returns whether the
    /// playlist changed.
    @discardableResult
    func insertSongs(_ songs: [PlaylistEntry], into playlistID: UUID, at index: Int) -> Bool {
        guard !songs.isEmpty else {
            return false
        }
        let previousPlaylists = playlists
        performMutation(
            action: "insertSongs count=\(songs.count) index=\(index) playlistID=\(playlistID.uuidString)",
            playlistIDs: [playlistID],
        ) {
            _ = try send(.insertPlaylistEntries(
                songs.map { $0.renewingEntryID() },
                at: index,
                playlistID: playlistID,
            ))
        }
        return playlists != previousPlaylists
    }

    /// Moves these entries, in this order, to `index` of the list as it is
    /// before the move: the rows of a drag dropped at that gap. One row
    /// moves by its ID; several are written as the new order in one
    /// transaction.
    func moveSongs(entryIDs: [String], in playlistID: UUID, toInsertionIndex index: Int) {
        reload(ids: [playlistID])
        guard let playlist = playlist(for: playlistID) else {
            return
        }
        let current = playlist.songs.map(\.entryID)
        let order = Self.order(current, moving: entryIDs, toInsertionIndex: index)
        guard order != current else {
            return
        }
        let moving = Self.held(entryIDs, in: current)
        if moving.count == 1, let entryID = moving.first, let destination = order.firstIndex(of: entryID) {
            moveSong(entryID: entryID, in: playlistID, to: destination)
            return
        }
        let byID = Dictionary(playlist.songs.map { ($0.entryID, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = order.compactMap { byID[$0] }
        performMutation(
            action: "moveSongs count=\(moving.count) index=\(index) playlistID=\(playlistID.uuidString)",
            playlistIDs: [playlistID],
        ) {
            _ = try send(.replacePlaylistEntries(entries, playlistID: playlistID))
        }
    }

    /// The list with `moving` (those it holds, in that order, each once)
    /// taken out and put back at the gap `index` named in the list before
    /// the move.
    nonisolated static func order(_ entryIDs: [String], moving: [String], toInsertionIndex index: Int) -> [String] {
        let moved = held(moving, in: entryIDs)
        guard !moved.isEmpty else {
            return entryIDs
        }
        let movedSet = Set(moved)
        let gap = max(0, min(index, entryIDs.count))
        let before = entryIDs.prefix(gap).count(where: movedSet.contains)
        var remaining = entryIDs.filter { !movedSet.contains($0) }
        remaining.insert(contentsOf: moved, at: gap - before)
        return remaining
    }

    /// The IDs the list holds, in their order, each once: a row named
    /// twice must not come back as two.
    private nonisolated static func held(_ moving: [String], in entryIDs: [String]) -> [String] {
        let present = Set(entryIDs)
        var seen = Set<String>()
        return moving.filter { present.contains($0) && seen.insert($0).inserted }
    }
}

private nonisolated extension PlaylistEntry {
    /// The same song as a new row: the store gives every added song its
    /// own entry ID.
    func renewingEntryID() -> PlaylistEntry {
        PlaylistEntry(
            trackID: trackID,
            title: title,
            artistName: artistName,
            albumID: albumID,
            albumTitle: albumTitle,
            artworkURL: artworkURL,
            durationMillis: durationMillis,
            trackNumber: trackNumber,
            lyrics: lyrics,
        )
    }
}
