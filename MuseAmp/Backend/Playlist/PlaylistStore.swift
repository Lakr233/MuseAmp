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
        reload()
        // importLegacyPlaylists is a destructive upsert that would wipe the
        // entries of an existing playlist with the same ID; creating must
        // never do that.
        if let existing = playlist(for: id) {
            return existing
        }
        return importPlaylist(id: id, name: name, coverImageData: coverImageData, entries: [])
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
        performMutation(action: "importPlaylist id=\(id.uuidString)") {
            _ = try send(.importLegacyPlaylists([candidate]))
        }
        return playlist(for: id) ?? candidate
    }

    func deletePlaylist(id: UUID) {
        performMutation(action: "deletePlaylist id=\(id.uuidString)") {
            _ = try send(.deletePlaylist(id: id))
        }
    }

    func deletePlaylists(ids: [UUID]) {
        performMutation(action: "deletePlaylists count=\(ids.count)") {
            for id in ids {
                _ = try send(.deletePlaylist(id: id))
            }
        }
    }

    func renamePlaylist(id: UUID, name: String) {
        performMutation(action: "renamePlaylist id=\(id.uuidString)") {
            _ = try send(.renamePlaylist(id: id, name: name))
        }
    }

    func updateCover(id: UUID, imageData: Data?) {
        performMutation(action: "updateCover id=\(id.uuidString)") {
            _ = try send(.updatePlaylistCover(id: id, imageData: imageData))
        }
    }

    @discardableResult
    func addSong(_ song: PlaylistEntry, to playlistID: UUID) -> Bool {
        let previousPlaylists = playlists
        performMutation(action: "addSong trackID=\(song.trackID) playlistID=\(playlistID.uuidString)") {
            _ = try send(.addPlaylistEntry(song.withFreshEntryID(), playlistID: playlistID))
        }
        return playlists != previousPlaylists
    }

    func updateLyrics(_ lyrics: String, trackID: String, playlistID: UUID) {
        performMutation(action: "updateLyrics trackID=\(trackID) playlistID=\(playlistID.uuidString)") {
            _ = try send(.updateEntryLyrics(lyrics: lyrics, trackID: trackID, playlistID: playlistID))
        }
    }

    func removeSong(at songIndex: Int, from playlistID: UUID) {
        performMutation(
            action: "removeSong index=\(songIndex) playlistID=\(playlistID.uuidString)",
            pruneLikedPlaylistIfNeededFor: playlistID,
        ) {
            _ = try send(.removePlaylistEntry(index: songIndex, playlistID: playlistID))
        }
    }

    func refreshSongs(in playlistID: UUID, using apiClient: APIClient) async -> Int {
        reload()
        guard let currentPlaylist = playlist(for: playlistID), !currentPlaylist.songs.isEmpty else {
            return 0
        }

        let songs = currentPlaylist.songs
        let fetched: [String: PlaylistEntry] = await withTaskGroup(of: (String, PlaylistEntry?).self) { group in
            for entry in songs {
                group.addTask {
                    guard let catalogSong = try? await apiClient.song(id: entry.trackID) else {
                        return (entry.trackID, nil)
                    }
                    let refreshed = PlaylistEntry(
                        trackID: catalogSong.id,
                        title: catalogSong.attributes.name,
                        artistName: catalogSong.attributes.artistName,
                        albumID: catalogSong.relationships?.albums?.data.first?.id,
                        albumTitle: catalogSong.attributes.albumName,
                        artworkURL: catalogSong.attributes.artwork?.url,
                        durationMillis: catalogSong.attributes.durationInMillis,
                        trackNumber: catalogSong.attributes.trackNumber,
                    )
                    return (entry.trackID, refreshed)
                }
            }

            var results: [String: PlaylistEntry] = [:]
            for await (trackID, refreshed) in group {
                if let refreshed {
                    results[trackID] = refreshed
                }
            }
            return results
        }

        var updatedCount = 0
        reload()
        guard var latestPlaylist = playlist(for: playlistID) else {
            return 0
        }
        for (index, existing) in latestPlaylist.songs.enumerated() {
            guard let refreshed = fetched[existing.trackID] else {
                continue
            }
            let merged = PlaylistEntry(
                entryID: existing.entryID,
                trackID: existing.trackID,
                title: refreshed.title,
                artistName: refreshed.artistName,
                albumID: refreshed.albumID ?? existing.albumID,
                albumTitle: refreshed.albumTitle ?? existing.albumTitle,
                artworkURL: refreshed.artworkURL,
                durationMillis: refreshed.durationMillis ?? existing.durationMillis,
                trackNumber: refreshed.trackNumber ?? existing.trackNumber,
                lyrics: existing.lyrics,
            )
            guard merged != existing else { continue }
            latestPlaylist.songs[index] = merged
            updatedCount += 1
        }

        if updatedCount > 0 {
            let saved = performMutation(action: "refreshSongs playlistID=\(playlistID.uuidString)") {
                // Single transactional replace: clear + per-entry re-add would
                // permanently drop the tail of the playlist on a mid-loop failure.
                _ = try send(.importLegacyPlaylists([latestPlaylist]))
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
        ) {
            _ = try send(.movePlaylistEntry(playlistID: playlistID, from: source, to: destination))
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
            pruneLikedPlaylistIfNeededFor: playlistID,
        ) {
            _ = try send(.clearPlaylistEntries(playlistID: playlistID))
        }
    }

    func mergeSongs(from sourceID: UUID, into targetID: UUID) {
        guard let source = playlist(for: sourceID), !source.songs.isEmpty else {
            return
        }
        for song in source.songs {
            _ = addSong(song, to: targetID)
        }
    }

    /// Appends `songs` to the target playlist in a single transactional write,
    /// skipping songs whose trackID is already present in the target.
    @discardableResult
    func mergeSongsSkippingDuplicates(
        _ songs: [PlaylistEntry],
        into playlistID: UUID,
    ) -> (added: Int, skippedDuplicates: Int) {
        reload()
        guard var playlist = playlist(for: playlistID) else { return (0, 0) }

        var seen = Set(playlist.songs.map(\.trackID))
        let appended = songs.compactMap { song -> PlaylistEntry? in
            seen.insert(song.trackID).inserted ? song.withFreshEntryID() : nil
        }
        let skipped = songs.count - appended.count
        guard !appended.isEmpty else { return (0, skipped) }

        playlist.songs += appended
        let saved = performMutation(action: "mergeSongsSkippingDuplicates playlistID=\(playlistID.uuidString)") {
            // Single transactional replace: per-entry adds would leave the
            // target partially merged on a mid-loop failure.
            _ = try send(.importLegacyPlaylists([playlist]))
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
        reload()
        guard var playlist = playlist(for: playlistID) else { return 0 }

        var seen: Set<String> = []
        let dedupedSongs = playlist.songs.filter { seen.insert($0.trackID).inserted }
        let removedCount = playlist.songs.count - dedupedSongs.count
        guard removedCount > 0 else { return 0 }

        playlist.songs = dedupedSongs
        let saved = performMutation(action: "removeDuplicateSongs playlistID=\(playlistID.uuidString)") {
            // Single transactional replace: removing entries one by one would
            // leave the playlist partially deduplicated on a mid-loop failure.
            _ = try send(.importLegacyPlaylists([playlist]))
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

    func reload() {
        do {
            playlists = try databaseManager.fetchPlaylists()
        } catch {
            AppLog.error(self, "reload failed: \(error)")
        }
    }

    func removeSong(trackID: String, from playlistID: UUID) {
        guard let songIndex = playlist(for: playlistID)?.songs.firstIndex(where: { $0.trackID == trackID })
        else {
            return
        }
        removeSong(at: songIndex, from: playlistID)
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
