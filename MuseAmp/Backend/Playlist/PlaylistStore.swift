//
//  PlaylistStore.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

nonisolated extension MuseAmpDatabaseKit.Playlist {
    static let likedSongsPlaylistID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    var isLikedSongsPlaylist: Bool {
        id == Self.likedSongsPlaylistID
    }

    var songs: [PlaylistEntry] {
        get { entries }
        set { entries = newValue }
    }
}

nonisolated enum LikedToggleResult: Equatable {
    case liked
    case unliked
    case playlistUnavailable
}

extension Notification.Name {
    nonisolated static let playlistsDidChange = Notification.Name("amusic.playlistsDidChange")
}

final class PlaylistStore {
    let databaseManager: DatabaseManager
    var cancellables: Set<AnyCancellable> = []

    var playlists: [Playlist] = []

    init(database: MusicLibraryDatabase) {
        databaseManager = database.databaseManager

        bindDatabaseEvents()
        reload()
        syncLikedSongsNameToCurrentLocale()
        ensureLikedSongsPlaylist()
    }

    @discardableResult
    func createPlaylist(id: UUID = UUID(), name: String, coverImageData: Data? = nil) -> Playlist {
        // importLegacyPlaylists is a destructive upsert that would wipe the
        // entries of an existing playlist with the same ID; creating must
        // never do that.
        reload(ids: [id])
        if let existing = playlist(for: id) {
            return existing
        }
        return importPlaylist(id: id, name: name, coverImageData: coverImageData, entries: [])
    }

    /// A new playlist holding these songs, written once (B15). Each song
    /// gets a new entry ID, as `addSongs` gives it.
    @discardableResult
    func createPlaylist(name: String, songs: [PlaylistEntry]) -> Playlist {
        importPlaylist(name: name, entries: songs.map { $0.withFreshEntryID() })
    }

    @discardableResult
    func importPlaylist(
        id: UUID = UUID(),
        name: String,
        coverImageData: Data? = nil,
        entries: [PlaylistEntry],
    ) -> Playlist {
        let candidate = Playlist(
            id: id,
            name: name,
            coverImageData: coverImageData,
            entries: entries,
        )
        performMutation(action: "importPlaylist id=\(id.uuidString)", playlistIDs: [id]) {
            _ = try send(.importLegacyPlaylists([candidate]))
        }
        return playlist(for: id) ?? candidate
    }

    func deletePlaylist(id: UUID) {
        deletePlaylists(ids: [id])
    }

    /// Deletes the playlists in one transaction. Liked Songs is never
    /// deleted, whatever a selection held (B6).
    func deletePlaylists(ids: [UUID]) {
        let ids = ids.filter { $0 != Playlist.likedSongsPlaylistID }
        guard !ids.isEmpty else {
            return
        }
        performMutation(action: "deletePlaylists count=\(ids.count)", playlistIDs: Set(ids)) {
            _ = try send(.deletePlaylists(ids: Set(ids)))
        }
    }

    func renamePlaylist(id: UUID, name: String) {
        performMutation(action: "renamePlaylist id=\(id.uuidString)", playlistIDs: [id]) {
            _ = try send(.renamePlaylist(id: id, name: name))
        }
    }

    func updateCover(id: UUID, imageData: Data?) {
        performMutation(action: "updateCover id=\(id.uuidString)", playlistIDs: [id]) {
            _ = try send(.updatePlaylistCover(id: id, imageData: imageData))
        }
    }

    @discardableResult
    func addSong(_ song: PlaylistEntry, to playlistID: UUID) -> Bool {
        addSongs([song], to: playlistID)
    }

    /// Appends the songs in one transaction, each under a new entry ID.
    /// Returns whether the playlist changed.
    @discardableResult
    func addSongs(_ songs: [PlaylistEntry], to playlistID: UUID) -> Bool {
        guard !songs.isEmpty else {
            return false
        }
        let previousPlaylists = playlists
        performMutation(
            action: "addSongs count=\(songs.count) playlistID=\(playlistID.uuidString)",
            playlistIDs: [playlistID],
        ) {
            _ = try send(.addPlaylistEntries(songs.map { $0.withFreshEntryID() }, playlistID: playlistID))
        }
        return playlists != previousPlaylists
    }

    func removeSong(at songIndex: Int, from playlistID: UUID) {
        performMutation(
            action: "removeSong index=\(songIndex) playlistID=\(playlistID.uuidString)",
            playlistIDs: [playlistID],
            pruneLikedPlaylistIfNeededFor: playlistID,
        ) {
            _ = try send(.removePlaylistEntry(index: songIndex, playlistID: playlistID))
        }
    }

    /// Removes one entry by its ID, so a stale index cannot remove the wrong
    /// song.
    func removeSong(entryID: String, from playlistID: UUID) {
        performMutation(
            action: "removeSong entryID=\(entryID) playlistID=\(playlistID.uuidString)",
            playlistIDs: [playlistID],
            pruneLikedPlaylistIfNeededFor: playlistID,
        ) {
            _ = try send(.removePlaylistEntries(entryIDs: [entryID], playlistID: playlistID))
        }
    }

    /// Refreshes the playlist's songs from `fetchSongs`, which answers fresh
    /// server songs by ID (the library resolver: bounded, shared requests,
    /// answers recorded). Songs without an answer keep their entry.
    func refreshSongs(
        in playlistID: UUID,
        fetchSongs: ([String]) async -> [String: CatalogSong],
    ) async -> Int {
        reload(ids: [playlistID])
        guard let currentPlaylist = playlist(for: playlistID), !currentPlaylist.songs.isEmpty else {
            return 0
        }

        let answers = await fetchSongs(currentPlaylist.songs.map(\.trackID))
        let fetched: [String: PlaylistEntry] = answers.mapValues { catalogSong in
            PlaylistEntry(
                trackID: catalogSong.id,
                title: catalogSong.attributes.name,
                artistName: catalogSong.attributes.artistName,
                albumID: catalogSong.relationships?.albums?.data.first?.id,
                albumTitle: catalogSong.attributes.albumName,
                artworkURL: catalogSong.attributes.artwork?.storableURL,
                durationMillis: catalogSong.attributes.durationInMillis,
                trackNumber: catalogSong.attributes.trackNumber,
            )
        }

        var updatedCount = 0
        reload(ids: [playlistID])
        guard var latestPlaylist = playlist(for: playlistID) else {
            return 0
        }
        for (index, existing) in latestPlaylist.songs.enumerated() {
            guard let refreshed = fetched[existing.trackID] else {
                continue
            }
            let merged = Self.mergeRefreshedEntry(existing: existing, refreshed: refreshed)
            guard merged != existing else { continue }
            latestPlaylist.songs[index] = merged
            updatedCount += 1
        }

        if updatedCount > 0 {
            let saved = performMutation(
                action: "refreshSongs playlistID=\(playlistID.uuidString)",
                playlistIDs: [playlistID],
            ) {
                // One transaction that updates only the changed rows; entries
                // added or removed meanwhile are kept as the list says.
                _ = try send(.replacePlaylistEntries(latestPlaylist.songs, playlistID: playlistID))
            }
            guard saved else { return 0 }
        }

        AppLog.info(
            self,
            "refreshSongs playlistID=\(playlistID.uuidString) fetched=\(fetched.count) updated=\(updatedCount)",
        )
        return updatedCount
    }

    func moveSong(in playlistID: UUID, from source: Int, to destination: Int) {
        performMutation(
            action: "moveSong playlistID=\(playlistID.uuidString) source=\(source) destination=\(destination)",
            playlistIDs: [playlistID],
        ) {
            _ = try send(.movePlaylistEntry(playlistID: playlistID, from: source, to: destination))
        }
    }

    /// Moves one entry, found by its ID, to `destination`.
    func moveSong(entryID: String, in playlistID: UUID, to destination: Int) {
        performMutation(
            action: "moveSong playlistID=\(playlistID.uuidString) entryID=\(entryID) destination=\(destination)",
            playlistIDs: [playlistID],
        ) {
            _ = try send(.movePlaylistEntryByID(entryID: entryID, toIndex: destination, playlistID: playlistID))
        }
    }

    @discardableResult
    func duplicatePlaylist(id: UUID) -> Playlist? {
        guard playlist(for: id) != nil else {
            return nil
        }

        var duplicated: Playlist?
        performMutation(action: "duplicatePlaylist id=\(id.uuidString)") {
            if case let .duplicatedPlaylist(playlist) = try send(.duplicatePlaylist(id: id)) {
                duplicated = playlist
            }
        }
        return duplicated
    }

    func clearSongs(in playlistID: UUID) {
        guard let playlist = playlist(for: playlistID), !playlist.songs.isEmpty else {
            return
        }
        performMutation(
            action: "clearSongs playlistID=\(playlistID.uuidString)",
            playlistIDs: [playlistID],
            pruneLikedPlaylistIfNeededFor: playlistID,
        ) {
            _ = try send(.clearPlaylistEntries(playlistID: playlistID))
        }
    }

    func mergeSongs(from sourceID: UUID, into targetID: UUID) {
        guard let source = playlist(for: sourceID), !source.songs.isEmpty else {
            return
        }
        addSongs(source.songs, to: targetID)
    }

    /// Appends `songs` to the target playlist in a single transactional write,
    /// skipping songs whose trackID is already present in the target.
    @discardableResult
    func mergeSongsSkippingDuplicates(
        _ songs: [PlaylistEntry],
        into playlistID: UUID,
    ) -> (added: Int, skippedDuplicates: Int) {
        reload(ids: [playlistID])
        guard let playlist = playlist(for: playlistID) else { return (0, 0) }

        var seen = Set(playlist.songs.map(\.trackID))
        let appended = songs.compactMap { song -> PlaylistEntry? in
            seen.insert(song.trackID).inserted ? song.withFreshEntryID() : nil
        }
        let skipped = songs.count - appended.count
        guard !appended.isEmpty else { return (0, skipped) }

        let saved = performMutation(
            action: "mergeSongsSkippingDuplicates playlistID=\(playlistID.uuidString)",
            playlistIDs: [playlistID],
        ) {
            // One transactional append: per-entry adds would leave the target
            // partially merged on a mid-loop failure.
            _ = try send(.addPlaylistEntries(appended, playlistID: playlistID))
        }
        guard saved else { return (0, skipped) }
        AppLog.info(self, "mergeSongsSkippingDuplicates playlistID=\(playlistID.uuidString) added=\(appended.count) skipped=\(skipped)")
        return (appended.count, skipped)
    }

    func duplicateSongCount(in playlistID: UUID) -> Int {
        guard let playlist = playlist(for: playlistID) else { return 0 }
        var seen: Set<String> = []
        return playlist.songs.count(where: { !seen.insert($0.trackID).inserted })
    }

    @discardableResult
    func removeDuplicateSongs(in playlistID: UUID) -> Int {
        reload(ids: [playlistID])
        guard let playlist = playlist(for: playlistID) else { return 0 }

        var seen: Set<String> = []
        let duplicateEntryIDs = Set(playlist.songs.filter { !seen.insert($0.trackID).inserted }.map(\.entryID))
        let removedCount = duplicateEntryIDs.count
        guard removedCount > 0 else { return 0 }

        let saved = performMutation(
            action: "removeDuplicateSongs playlistID=\(playlistID.uuidString)",
            playlistIDs: [playlistID],
        ) {
            // One transaction: removing entries one by one would leave the
            // playlist partially deduplicated on a mid-loop failure.
            _ = try send(.removePlaylistEntries(entryIDs: duplicateEntryIDs, playlistID: playlistID))
        }
        guard saved else { return 0 }
        AppLog.info(self, "removeDuplicateSongs playlistID=\(playlistID.uuidString) removed=\(removedCount)")
        return removedCount
    }

    func playlist(for id: UUID) -> Playlist? {
        playlists.first { $0.id == id }
    }

    func likedSongsPlaylist() -> Playlist? {
        playlist(for: Playlist.likedSongsPlaylistID)
    }

    func isLiked(trackID: String) -> Bool {
        likedSongsPlaylist()?.songs.contains { $0.trackID == trackID } == true
    }

    @discardableResult
    func toggleLiked(_ song: PlaylistEntry) -> LikedToggleResult {
        guard let likedPlaylist = ensureLikedSongsPlaylist() else {
            return .playlistUnavailable
        }
        if isLiked(trackID: song.trackID) {
            removeSong(trackID: song.trackID, from: likedPlaylist.id)
            return .unliked
        }
        _ = addSong(song, to: likedPlaylist.id)
        return .liked
    }

    /// Likes these songs in one write: one `addSongs`, one reload, one
    /// notification however many there are. Songs liked already, and
    /// repeats within the list, are left out, so a song is never liked
    /// twice. Returns the entries liked now, empty when there was nothing
    /// to like, or nil when Liked Songs could not be made or written.
    @discardableResult
    func like(_ entries: [PlaylistEntry]) -> [PlaylistEntry]? {
        guard !entries.isEmpty else {
            return []
        }
        guard let likedPlaylist = ensureLikedSongsPlaylist() else {
            return nil
        }
        var known = Set(likedPlaylist.songs.map(\.trackID))
        let fresh = entries.filter { known.insert($0.trackID).inserted }
        guard !fresh.isEmpty else {
            return []
        }
        return addSongs(fresh, to: likedPlaylist.id) ? fresh : nil
    }

    func reload() {
        do {
            playlists = try databaseManager.fetchPlaylists()
        } catch {
            AppLog.error(self, "reload failed: \(error)")
        }
    }

    /// Re-reads only these playlists and keeps the list ordered like
    /// `fetchPlaylists()` (most recently updated first). A playlist that no
    /// longer exists is dropped.
    func reload(ids: Set<UUID>) {
        guard !ids.isEmpty else {
            return
        }
        var updated = playlists.filter { !ids.contains($0.id) }
        do {
            for id in ids {
                if let playlist = try databaseManager.fetchPlaylist(id: id) {
                    updated.append(playlist)
                }
            }
        } catch {
            AppLog.error(self, "reload(ids:) failed count=\(ids.count): \(error)")
            return
        }
        playlists = updated.sorted { $0.updatedAt > $1.updatedAt }
    }

    func removeSong(trackID: String, from playlistID: UUID) {
        guard let entryID = playlist(for: playlistID)?.songs.first(where: { $0.trackID == trackID })?.entryID
        else {
            return
        }
        removeSong(entryID: entryID, from: playlistID)
    }

    /// The refreshed catalog data for an entry. A field the catalog left empty
    /// keeps the stored value, so a partial answer never blanks a title,
    /// artist or artwork.
    nonisolated static func mergeRefreshedEntry(existing: PlaylistEntry, refreshed: PlaylistEntry) -> PlaylistEntry {
        PlaylistEntry(
            entryID: existing.entryID,
            trackID: existing.trackID,
            title: refreshed.title.nonEmpty ?? existing.title,
            artistName: refreshed.artistName.nonEmpty ?? existing.artistName,
            albumID: refreshed.albumID?.nonEmpty ?? existing.albumID,
            albumTitle: refreshed.albumTitle?.nonEmpty ?? existing.albumTitle,
            artworkURL: refreshed.artworkURL?.nonEmpty ?? existing.artworkURL,
            durationMillis: refreshed.durationMillis ?? existing.durationMillis,
            trackNumber: refreshed.trackNumber ?? existing.trackNumber,
            lyrics: existing.lyrics,
        )
    }
}

private nonisolated extension String {
    var nonEmpty: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}

private nonisolated extension PlaylistEntry {
    func withFreshEntryID() -> PlaylistEntry {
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
