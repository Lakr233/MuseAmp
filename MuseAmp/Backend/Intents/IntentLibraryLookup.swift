//
//  IntentLibraryLookup.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

/// What the App Intent entity queries read: playlists, albums, artists and
/// songs by ID, by typed or spoken text, and the few that Shortcuts and
/// Siri suggest. Text matching folds case, width and Chinese script like
/// Search does, but reads the library directly: it never builds the search
/// index and never touches Search history.
@MainActor
struct IntentLibraryLookup {
    /// Suggestions are short lists: Siri phrases expand over every one.
    nonisolated static let suggestionLimit = 15
    nonisolated static let matchLimit = 50

    let databaseManager: DatabaseManager
    let playlistStore: PlaylistStore
    let playHistoryStore: PlayHistoryStore

    init(databaseManager: DatabaseManager, playlistStore: PlaylistStore, playHistoryStore: PlayHistoryStore) {
        self.databaseManager = databaseManager
        self.playlistStore = playlistStore
        self.playHistoryStore = playHistoryStore
    }

    init(environment: AppEnvironment) {
        self.init(
            databaseManager: environment.databaseManager,
            playlistStore: environment.playlistStore,
            playHistoryStore: environment.playHistoryStore,
        )
    }

    /// The shared environment; loading it does not wait for the saved
    /// queue, which no query reads.
    static func load() async throws -> IntentLibraryLookup {
        try await IntentLibraryLookup(environment: AppDelegate.environmentLoader.load())
    }

    // MARK: - Playlists

    func playlists(ids: [UUID]) -> [Playlist] {
        ids.compactMap(playlistStore.playlist(for:))
    }

    func playlists(matching text: String) -> [Playlist] {
        IntentTextMatch.rank(playlistStore.playlists, matching: text, limit: Self.matchLimit) { playlist in
            [SearchFieldText(role: .name, text: playlist.name)]
        }
    }

    /// Liked Songs first, as in CarPlay, then the most recently changed.
    func suggestedPlaylists() -> [Playlist] {
        let liked = playlistStore.likedSongsPlaylist().map { [$0] } ?? []
        let others = playlistStore.playlists.filter { !$0.isLikedSongsPlaylist }
        return Array((liked + others).prefix(Self.suggestionLimit))
    }

    // MARK: - Albums

    func albums(ids: [String]) async throws -> [AlbumGroup] {
        try await databaseManager.read { manager in
            try ids.compactMap { try manager.album(albumID: $0) }
        }
    }

    func albums(matching text: String) async throws -> [AlbumGroup] {
        try await databaseManager.read { manager in
            try IntentTextMatch.rank(manager.albums(order: .title).rows, matching: text, limit: Self.matchLimit) { album in
                [
                    SearchFieldText(role: .name, text: album.albumTitle),
                    SearchFieldText(role: .artist, text: album.albumArtistName ?? album.artistName),
                ]
            }
        }
    }

    /// Recently played albums, then recently added ones. Reads only those
    /// rows: the system asks for suggestions after every App Shortcut
    /// parameter refresh.
    func suggestedAlbums() async throws -> [AlbumGroup] {
        let playedIDs = Self.recentlyPlayedIDs(playHistoryStore.albumLastPlayedDates(), limit: Self.historyScanLimit)
        let limit = Self.suggestionLimit
        return try await databaseManager.read { manager in
            var result: [AlbumGroup] = []
            var known: Set<String> = []
            for albumID in playedIDs where !albumID.isEmpty {
                guard result.count < limit else { break }
                if let album = try manager.album(albumID: albumID), known.insert(album.albumID).inserted {
                    result.append(album)
                }
            }
            if result.count < limit {
                let recentlyAdded = try manager.albums(order: .recentlyAdded, limit: limit).rows
                result += recentlyAdded.lazy.filter { !known.contains($0.albumID) }.prefix(limit - result.count)
            }
            return result
        }
    }

    // MARK: - Artists

    /// The unknown artist ("" key) is never an entity.
    func artists(keys: [String]) async throws -> [LibraryArtist] {
        try await databaseManager.read { manager in
            try keys.filter { !$0.isEmpty }.compactMap { try manager.artist(key: $0) }
        }
    }

    func artists(matching text: String) async throws -> [LibraryArtist] {
        try await databaseManager.read { manager in
            let artists = try manager.artists().rows.filter { !$0.key.isEmpty }
            return IntentTextMatch.rank(artists, matching: text, limit: Self.matchLimit) { artist in
                [SearchFieldText(role: .name, text: artist.name)]
            }
        }
    }

    /// The main artists of recently played songs, then the artists with
    /// the most songs.
    func suggestedArtists() async throws -> [LibraryArtist] {
        let recentTrackIDs = Self.recentlyPlayedIDs(playHistoryStore.trackLastPlayedDates(), limit: Self.historyScanLimit)
        return try await databaseManager.read { manager in
            let credits = try manager.credits(forTrackIDs: recentTrackIDs)
            var keys: [String] = []
            var seen: Set<String> = []
            for trackID in recentTrackIDs {
                for credit in credits[trackID] ?? [] where credit.role == .main && !credit.key.isEmpty {
                    if seen.insert(credit.key).inserted {
                        keys.append(credit.key)
                    }
                }
            }
            var result = try keys.compactMap { try manager.artist(key: $0) }.filter(\.isListed)
            if result.count < Self.suggestionLimit {
                let known = Set(result.map(\.key))
                result += try manager.artistsBySongCount(limit: Self.suggestionLimit)
                    .filter { !known.contains($0.key) }
            }
            return Array(result.prefix(Self.suggestionLimit))
        }
    }

    // MARK: - Songs

    /// In the order of `ids`.
    func songs(ids: [String]) async throws -> [LibrarySongRow] {
        try await databaseManager.read { manager in
            let records = try manager.tracks(byIDs: ids)
            return ids.compactMap { records[$0].map(LibrarySongRow.init) }
        }
    }

    /// One read of the song rows (the columns a list shows, not the search
    /// index), matched on title, artist and album.
    func songs(matching text: String) async throws -> [LibrarySongRow] {
        try await databaseManager.read { manager in
            try IntentTextMatch.rank(manager.songs(order: .title).rows, matching: text, limit: Self.matchLimit) { song in
                [
                    SearchFieldText(role: .name, text: song.title),
                    SearchFieldText(role: .artist, text: song.artistName),
                    SearchFieldText(role: .album, text: song.albumTitle),
                ]
            }
        }
    }

    /// Recently played songs, then recently added ones.
    func suggestedSongs() async throws -> [LibrarySongRow] {
        let recentTrackIDs = Self.recentlyPlayedIDs(playHistoryStore.trackLastPlayedDates(), limit: Self.suggestionLimit)
        return try await databaseManager.read { manager in
            let records = try manager.tracks(byIDs: recentTrackIDs)
            var result = recentTrackIDs.compactMap { records[$0].map(LibrarySongRow.init) }
            if result.count < Self.suggestionLimit {
                let known = Set(result.map(\.trackID))
                let recentlyAdded = try manager.songs(order: .recentlyAdded, limit: Self.suggestionLimit).rows
                result += recentlyAdded.lazy.filter { !known.contains($0.trackID) }.prefix(Self.suggestionLimit - result.count)
            }
            return result
        }
    }

    // MARK: - Spotlight

    /// Every playlist, Liked Songs included.
    func allPlaylists() -> [Playlist] {
        playlistStore.playlists
    }

    /// Every album, as the Albums list shows them. Nil while the browse
    /// index is building, when the list may not be whole.
    func allAlbums() async throws -> [AlbumGroup]? {
        try await databaseManager.read { manager in
            let list = try manager.albums(order: .title)
            return list.isComplete ? list.rows : nil
        }
    }

    /// The artists the Artists list shows, without the unknown artist. Nil
    /// while the browse index is building.
    func allArtists() async throws -> [LibraryArtist]? {
        try await databaseManager.read { manager in
            let list = try manager.artists()
            return list.isComplete ? list.rows.filter { !$0.key.isEmpty } : nil
        }
    }

    // MARK: - Play history

    /// How many recently played songs or albums suggestions look through.
    nonisolated static let historyScanLimit = 100

    /// Song or album IDs, most recent first; ties keep a stable order.
    nonisolated static func recentlyPlayedIDs(_ lastPlayed: [String: Date], limit: Int) -> [String] {
        lastPlayed
            .sorted { lhs, rhs in lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value }
            .prefix(limit)
            .map(\.key)
    }
}

/// Ranks items against typed or spoken text with Search's matcher. Exact
/// matches (whole, prefix, word start, contains) come first; near misses
/// only when nothing matches exactly, for a word Siri heard slightly wrong.
nonisolated enum IntentTextMatch {
    static func rank<Item>(
        _ items: [Item],
        matching text: String,
        limit: Int,
        fields: (Item) -> [SearchFieldText],
    ) -> [Item] {
        guard let query = SearchQuery(text) else {
            return []
        }
        let itemFields = items.map(fields)
        let exact = rank(items, fields: itemFields, query: query, tier: .exact, limit: limit)
        guard exact.isEmpty else {
            return exact
        }
        return rank(items, fields: itemFields, query: query, tier: .fuzzy, limit: limit)
    }

    private static func rank<Item>(
        _ items: [Item],
        fields itemFields: [[SearchFieldText]],
        query: SearchQuery,
        tier: SearchMatchTier,
        limit: Int,
    ) -> [Item] {
        var matches: [(offset: Int, match: SearchMetadataMatch)] = []
        for (offset, fields) in itemFields.enumerated() {
            if let match = SearchMatcher.matchMetadata(fields, query: query, tier: tier) {
                matches.append((offset, match))
            }
        }
        matches.sort { lhs, rhs in
            SearchMetadataMatch.ranks(lhs.match, before: rhs.match) ?? (lhs.offset < rhs.offset)
        }
        return matches.prefix(limit).map { items[$0.offset] }
    }
}
