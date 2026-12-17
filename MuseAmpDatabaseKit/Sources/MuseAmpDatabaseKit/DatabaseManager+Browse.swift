//
//  DatabaseManager+Browse.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Browse lists and the artist entity. Every read throws on failure and
/// never returns an empty list in place of an error. They do no work on
/// the calling thread beyond the query, so call them through `read` from
/// screens.
///
/// While the browse index builds (after an upgrade, a downgrade round trip
/// or a repair, `browseIndexState != .ready`), songs and albums come from
/// the slower path sorted by text, without sections, and artists return
/// what exists so far; `isComplete` is false then.
public extension DatabaseManager {
    // MARK: - Lists

    /// `limit` keeps the first rows of the order (the most recently added,
    /// say) and reads only those once the browse index is ready.
    func songs(order: LibrarySongOrder, scope: LibrarySongScope = .all, limit: Int? = nil) throws -> LibraryList<LibrarySongRow> {
        let store = try requireIndexStore()
        guard isBrowseReady(store) else {
            let rows = try BrowseFallback.songs(store.tracks(in: scope), order: order)
            return LibraryList(rows: Array(rows.prefix(limit ?? rows.count)), sections: [], isComplete: false)
        }
        let result = try store.songRows(order: order, scope: scope, limit: limit)
        return LibraryList(rows: result.rows, sections: result.sections, isComplete: true)
    }

    /// `limit` as for `songs`.
    func albums(order: LibraryAlbumOrder, scope: LibraryAlbumScope = .all, limit: Int? = nil) throws -> LibraryList<AlbumGroup> {
        let store = try requireIndexStore()
        guard isBrowseReady(store) else {
            let albums: [AlbumGroup] = switch scope {
            case .all:
                try store.listAlbums(artworkFileExists: cacheCoordinator.hasArtwork)
            case .ownedBy, .appearsOn:
                store.browseEnabled ? try store.albumRows(order: .title, scope: scope).albums : []
            }
            let rows = BrowseFallback.albums(albums, order: order)
            return LibraryList(
                rows: Array(rows.prefix(limit ?? rows.count)),
                sections: [],
                isComplete: false,
            )
        }
        let result = try store.albumRows(order: order, scope: scope, limit: limit)
        return LibraryList(rows: result.albums, sections: result.sections, isComplete: true)
    }

    /// Listed artists by name (performers that own an album or are a main
    /// credit, and the unknown artist last). `includeUnlisted` adds
    /// guests-only artists and compilation labels.
    func artists(includeUnlisted: Bool = false) throws -> LibraryList<LibraryArtist> {
        let store = try requireIndexStore()
        guard store.browseEnabled else {
            return LibraryList(rows: [], sections: [], isComplete: false)
        }
        let ready = browseStatus.isReady
        let result = try store.artistRows(includeUnlisted: includeUnlisted)
        return LibraryList(
            rows: result.artists,
            sections: ready ? result.sections : [],
            isComplete: ready,
        )
    }

    /// Listed artists with the most songs first (then by name), without
    /// the unknown artist; at most `limit`, read with the song-count index.
    /// Empty until the browse index exists.
    func artistsBySongCount(limit: Int) throws -> [LibraryArtist] {
        let store = try requireIndexStore()
        guard store.browseEnabled else {
            return []
        }
        return try store.artistRowsBySongCount(limit: limit)
    }

    // MARK: - Single entities

    /// One local album, or nil when no track of it is in the library.
    func album(albumID: String) throws -> AlbumGroup? {
        let store = try requireIndexStore()
        if isBrowseReady(store), let album = try store.albumRow(albumID: albumID) {
            return album
        }
        return try store.album(albumID: albumID, artworkFileExists: cacheCoordinator.hasArtwork)
    }

    func artist(key: String) throws -> LibraryArtist? {
        let store = try requireIndexStore()
        guard store.browseEnabled else {
            return nil
        }
        return try store.artistRow(key: key)
    }

    /// The local artist page in one read: own albums and albums appeared
    /// on (newest first), and songs that name the artist in title order (at
    /// most `songLimit`). Nil when the library has nothing by this artist.
    func artistPage(key: String, songLimit: Int? = nil) throws -> LibraryArtistPage? {
        let store = try requireIndexStore()
        guard store.browseEnabled, let artist = try store.artistRow(key: key) else {
            return nil
        }
        func newestFirst(_ albums: [AlbumGroup]) -> [AlbumGroup] {
            albums.sorted {
                BrowseDerivation.isNewer(
                    ($0.year, $0.latestAddedAt ?? .distantPast, $0.albumID),
                    ($1.year, $1.latestAddedAt ?? .distantPast, $1.albumID),
                )
            }
        }
        let own = try store.albumRows(order: .title, scope: .ownedBy(artistKey: key)).albums
        let appearsOn = try store.albumRows(order: .title, scope: .appearsOn(artistKey: key)).albums
        let songs = try store.songRows(order: .title, scope: .artist(key: key), limit: songLimit).rows
        return LibraryArtistPage(artist: artist, ownAlbums: newestFirst(own), appearsOn: newestFirst(appearsOn), songs: songs)
    }

    /// What Play and Shuffle on an artist (page, search result, menu) play:
    /// songs naming it as main or also-on credit, newest album first, each
    /// album in track order, then its guest appearances in the same order.
    /// Only tracks in the library; the caller skips files that are missing.
    func artistPlaybackQueue(key: String) throws -> [LibrarySongRow] {
        let store = try requireIndexStore()
        guard store.browseEnabled else {
            return []
        }
        return try store.artistPlaybackQueue(key: key)
    }

    /// Credits of these tracks by track ID, in credit order (main first,
    /// then also-on, then guests). Tracks the browse index has not reached
    /// yet are absent.
    func credits(forTrackIDs trackIDs: some Collection<String>) throws -> [String: [ArtistCredit]] {
        let store = try requireIndexStore()
        guard store.browseEnabled else {
            return [:]
        }
        return try store.credits(forTrackIDs: trackIDs)
    }

    /// Owners of these albums by album ID (main, then also-on), from their
    /// album-artist credit. Compilations and unknown albums are absent.
    func albumOwners(forAlbumIDs albumIDs: some Collection<String>) throws -> [String: [ArtistCredit]] {
        let store = try requireIndexStore()
        guard store.browseEnabled else {
            return [:]
        }
        return try store.albumOwners(forAlbumIDs: Array(albumIDs))
    }

    /// Identity keys of whole credits in the library, for parsing the
    /// credits of server-only songs the same way.
    func knownCreditKeys() throws -> Set<String> {
        let store = try requireIndexStore()
        guard store.browseEnabled else {
            return []
        }
        return try store.knownCreditKeys()
    }
}

extension DatabaseManager {
    func isBrowseReady(_ store: IndexStore) -> Bool {
        store.browseEnabled && browseStatus.isReady
    }
}

/// The slower path while the browse index builds: today's grouping and a
/// plain text sort, without keys.
enum BrowseFallback {
    static func songs(_ tracks: [AudioTrackRecord], order: LibrarySongOrder) -> [LibrarySongRow] {
        let sorted: [AudioTrackRecord] = switch order {
        case .title:
            tracks.sorted { compare([$0.title, $0.artistName, $0.trackID], [$1.title, $1.artistName, $1.trackID]) }
        case .artist:
            tracks.sorted {
                if !textEqual($0.artistName, $1.artistName) || !textEqual($0.albumTitle, $1.albumTitle) || $0.albumID != $1.albumID {
                    return compare([$0.artistName, $0.albumTitle, $0.albumID], [$1.artistName, $1.albumTitle, $1.albumID])
                }
                return AudioTrackRecord.isInAlbumOrder($0, $1)
            }
        case .album:
            tracks.sorted {
                if !textEqual($0.albumTitle, $1.albumTitle) || $0.albumID != $1.albumID {
                    return compare([$0.albumTitle, $0.albumID], [$1.albumTitle, $1.albumID])
                }
                return AudioTrackRecord.isInAlbumOrder($0, $1)
            }
        case .recentlyAdded:
            tracks.sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.trackID < $1.trackID }
        case .duration:
            tracks.sorted {
                $0.durationSeconds != $1.durationSeconds
                    ? $0.durationSeconds > $1.durationSeconds
                    : compare([$0.title, $0.trackID], [$1.title, $1.trackID])
            }
        }
        return sorted.map(LibrarySongRow.init)
    }

    static func albums(_ albums: [AlbumGroup], order: LibraryAlbumOrder) -> [AlbumGroup] {
        switch order {
        case .title:
            albums.sorted { compare([$0.albumTitle, $0.artistName, $0.albumID], [$1.albumTitle, $1.artistName, $1.albumID]) }
        case .artist:
            albums.sorted { compare([$0.artistName, $0.albumTitle, $0.albumID], [$1.artistName, $1.albumTitle, $1.albumID]) }
        case .recentlyAdded:
            albums.sorted {
                let left = $0.latestAddedAt ?? $0.latestModifiedAt ?? .distantPast
                let right = $1.latestAddedAt ?? $1.latestModifiedAt ?? .distantPast
                return left != right ? left > right : $0.albumID < $1.albumID
            }
        case .trackCount:
            albums.sorted { $0.trackCount != $1.trackCount ? $0.trackCount > $1.trackCount : compare([$0.albumTitle, $0.albumID], [$1.albumTitle, $1.albumID]) }
        case .duration:
            albums.sorted {
                $0.totalDurationSeconds != $1.totalDurationSeconds
                    ? $0.totalDurationSeconds > $1.totalDurationSeconds
                    : compare([$0.albumTitle, $0.albumID], [$1.albumTitle, $1.albumID])
            }
        }
    }

    private static func textEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedCaseInsensitiveCompare(rhs) == .orderedSame
    }

    private static func compare(_ lhs: [String], _ rhs: [String]) -> Bool {
        for (left, right) in zip(lhs, rhs) {
            let order = left.localizedCaseInsensitiveCompare(right)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            if left != right {
                return left < right
            }
        }
        return false
    }
}
