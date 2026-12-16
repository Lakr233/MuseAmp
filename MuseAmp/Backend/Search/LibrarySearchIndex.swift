//
//  LibrarySearchIndex.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

/// An immutable snapshot of everything search compares (SEARCH_DESIGN 4.2):
/// folded fields per track, album, artist and playlist, and folded lyrics in
/// timeline order. Original lyrics are not kept; they are read again only
/// for the hits on screen. Updates return a new snapshot, so a search in
/// progress keeps the one it started with.
nonisolated struct LibrarySearchIndex: Sendable {
    nonisolated struct Track: Sendable {
        let record: AudioTrackRecord
        /// Title (full, not sanitized), artist, album, album artist.
        let fields: [SearchFieldText]
        let duplicateKey: SongKey
        /// Nil when the song has no lyrics or they are not read yet.
        var lyrics: FoldedLines?
    }

    /// Folded title and artist: a server song with the same key and a
    /// duration within 2 seconds is the same song (SEARCH_DESIGN 1.6).
    nonisolated struct SongKey: Hashable, Sendable {
        let title: [UInt16]
        let artist: [UInt16]
    }

    nonisolated struct Album: Sendable {
        let group: AlbumGroup
        let fields: [SearchFieldText]
        let duplicateKey: SongKey
    }

    nonisolated struct Artist: Sendable {
        let reference: ArtistReference
        let fields: [SearchFieldText]
        /// Album order: albums by title, then each album's tracks in order.
        let trackIDs: [String]
        let albumCount: Int
        let artworkTrackID: String?
    }

    nonisolated struct PlaylistItem: Sendable {
        nonisolated struct Song: Sendable {
            let title: String
            let fields: [SearchFieldText]
        }

        let id: UUID
        let name: String
        let fields: [SearchFieldText]
        let songs: [Song]
    }

    /// What changed since the snapshot was built. Inserted and updated
    /// tracks are both "upserted".
    nonisolated struct Update: Sendable {
        var upsertedTracks: [AudioTrackRecord] = []
        var deletedTrackIDs: Set<String> = []
        /// A nil value removes the song's lyrics.
        var lyrics: [String: FoldedLines?] = [:]
        /// A nil value removes the album.
        var albums: [String: AlbumGroup?] = [:]
        /// Replaces every playlist when set.
        var playlists: [Playlist]?

        var isEmpty: Bool {
            upsertedTracks.isEmpty && deletedTrackIDs.isEmpty && lyrics.isEmpty && albums.isEmpty && playlists == nil
        }
    }

    let state: SearchIndexState
    let includesArtists: Bool
    let tracks: [Track]
    let trackPositions: [String: Int]
    let albums: [Album]
    let albumPositions: [String: Int]
    let artists: [Artist]
    let playlists: [PlaylistItem]
    let songKeys: [SongKey: [Int]]
    let albumKeys: [SongKey: [Int]]
    /// Keys of every artist the library names, for server duplicates.
    let artistKeys: Set<String>

    static let empty = LibrarySearchIndex(
        state: .empty,
        includesArtists: false,
        tracks: [],
        albums: [],
        artists: [],
        playlists: [],
    )

    private init(
        state: SearchIndexState,
        includesArtists: Bool,
        tracks: [Track],
        albums: [Album],
        artists: [Artist],
        playlists: [PlaylistItem],
    ) {
        self.state = state
        self.includesArtists = includesArtists
        self.tracks = tracks
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
        var trackPositions: [String: Int] = [:]
        trackPositions.reserveCapacity(tracks.count)
        var songKeys: [SongKey: [Int]] = [:]
        for (position, track) in tracks.enumerated() {
            trackPositions[track.record.trackID] = position
            songKeys[track.duplicateKey, default: []].append(position)
        }
        self.trackPositions = trackPositions
        self.songKeys = songKeys
        var albumPositions: [String: Int] = [:]
        var albumKeys: [SongKey: [Int]] = [:]
        for (position, album) in albums.enumerated() {
            albumPositions[album.group.albumID] = position
            albumKeys[album.duplicateKey, default: []].append(position)
        }
        self.albumPositions = albumPositions
        self.albumKeys = albumKeys
        artistKeys = Set(artists.map(\.reference.key))
    }

    var hasLyrics: Bool {
        state == .ready
    }

    func track(withID trackID: String) -> Track? {
        trackPositions[trackID].map { tracks[$0] }
    }

    // MARK: - Building

    /// Titles, artists, albums and playlists; lyrics come later through
    /// ``withLyrics(_:)``.
    static func build(
        tracks records: [AudioTrackRecord],
        albums groups: [AlbumGroup],
        playlists: [Playlist],
        includesArtists: Bool,
    ) -> LibrarySearchIndex {
        var folder = FoldMemo()
        let tracks = records.map { makeTrack($0, lyrics: nil, folder: &folder) }
        let albums = groups.map { makeAlbum($0, folder: &folder) }
        return LibrarySearchIndex(
            state: .metadataReady,
            includesArtists: includesArtists,
            tracks: tracks,
            albums: albums,
            artists: includesArtists ? makeArtists(from: records, folder: &folder) : [],
            playlists: playlists.map { makePlaylist($0, folder: &folder) },
        )
    }

    /// The same snapshot with lyrics, marked ready. Tracks missing from
    /// `lyrics` have none.
    func withLyrics(_ lyrics: [String: FoldedLines]) -> LibrarySearchIndex {
        var tracks = tracks
        for index in tracks.indices {
            tracks[index].lyrics = lyrics[tracks[index].record.trackID]
        }
        return LibrarySearchIndex(
            state: .ready,
            includesArtists: includesArtists,
            tracks: tracks,
            albums: albums,
            artists: artists,
            playlists: playlists,
        )
    }

    /// A new snapshot with `update` applied. Derived artists are rebuilt
    /// from the tracks.
    func applying(_ update: Update) -> LibrarySearchIndex {
        guard !update.isEmpty else {
            return self
        }
        var folder = FoldMemo()
        var upserted: [String: AudioTrackRecord] = [:]
        for record in update.upsertedTracks {
            upserted[record.trackID] = record
        }

        var newTracks: [Track] = []
        newTracks.reserveCapacity(tracks.count + upserted.count)
        for track in tracks {
            let trackID = track.record.trackID
            guard !update.deletedTrackIDs.contains(trackID) else {
                continue
            }
            let lyrics = update.lyrics[trackID] ?? track.lyrics
            if let record = upserted.removeValue(forKey: trackID) {
                newTracks.append(Self.makeTrack(record, lyrics: lyrics, folder: &folder))
            } else {
                var kept = track
                kept.lyrics = lyrics
                newTracks.append(kept)
            }
        }
        // What is left was not in the snapshot: new tracks, in input order.
        for record in update.upsertedTracks {
            guard let latest = upserted.removeValue(forKey: record.trackID),
                  !update.deletedTrackIDs.contains(record.trackID)
            else {
                continue
            }
            let lyrics = update.lyrics[record.trackID] ?? nil
            newTracks.append(Self.makeTrack(latest, lyrics: lyrics, folder: &folder))
        }

        var newAlbums = albums
        if !update.albums.isEmpty {
            newAlbums = albums.compactMap { album in
                guard let replacement = update.albums[album.group.albumID] else {
                    return album
                }
                return replacement.map { Self.makeAlbum($0, folder: &folder) }
            }
            let known = Set(albums.map(\.group.albumID))
            for albumID in update.albums.keys.sorted() where !known.contains(albumID) {
                if let group = update.albums[albumID] ?? nil {
                    newAlbums.append(Self.makeAlbum(group, folder: &folder))
                }
            }
        }

        let tracksChanged = !update.upsertedTracks.isEmpty || !update.deletedTrackIDs.isEmpty
        return LibrarySearchIndex(
            state: state,
            includesArtists: includesArtists,
            tracks: newTracks,
            albums: newAlbums,
            artists: includesArtists && tracksChanged
                ? Self.makeArtists(from: newTracks.map(\.record), folder: &folder)
                : artists,
            playlists: update.playlists.map { $0.map { Self.makePlaylist($0, folder: &folder) } } ?? playlists,
        )
    }
}

// MARK: - Entries

private nonisolated extension LibrarySearchIndex {
    /// Folds each distinct string once per build: artist and album names
    /// repeat across tracks.
    struct FoldMemo {
        private var cache: [String: [UInt16]] = [:]

        mutating func fold(_ text: String) -> [UInt16] {
            if let cached = cache[text] {
                return cached
            }
            let units = SearchTextFolder.fold(text)
            cache[text] = units
            return units
        }
    }

    static func makeTrack(_ record: AudioTrackRecord, lyrics: FoldedLines?, folder: inout FoldMemo) -> Track {
        let title = folder.fold(record.title)
        let artist = folder.fold(record.artistName)
        var fields = [
            SearchFieldText(role: .name, units: title),
            SearchFieldText(role: .artist, units: artist),
        ]
        if !record.albumTitle.isEmpty {
            fields.append(SearchFieldText(role: .album, units: folder.fold(record.albumTitle)))
        }
        if let albumArtist = record.albumArtistName, !albumArtist.isEmpty, albumArtist != record.artistName {
            fields.append(SearchFieldText(role: .album, units: folder.fold(albumArtist)))
        }
        return Track(
            record: record,
            fields: fields,
            duplicateKey: SongKey(title: title, artist: artist),
            lyrics: lyrics,
        )
    }

    static func makeAlbum(_ group: AlbumGroup, folder: inout FoldMemo) -> Album {
        let title = folder.fold(group.albumTitle)
        let albumArtist = folder.fold(group.albumArtistName.flatMap { $0.isEmpty ? nil : $0 } ?? group.artistName)
        var fields = [
            SearchFieldText(role: .name, units: title),
            SearchFieldText(role: .artist, units: folder.fold(group.artistName)),
        ]
        if let name = group.albumArtistName, !name.isEmpty, name != group.artistName {
            fields.append(SearchFieldText(role: .artist, units: albumArtist))
        }
        return Album(group: group, fields: fields, duplicateKey: SongKey(title: title, artist: albumArtist))
    }

    static func makePlaylist(_ playlist: Playlist, folder: inout FoldMemo) -> PlaylistItem {
        PlaylistItem(
            id: playlist.id,
            name: playlist.name,
            fields: [SearchFieldText(role: .name, units: folder.fold(playlist.name))],
            songs: playlist.entries.map { entry in
                PlaylistItem.Song(
                    title: entry.title,
                    fields: [
                        SearchFieldText(role: .secondary, units: folder.fold(entry.title)),
                        SearchFieldText(role: .secondary, units: folder.fold(entry.artistName)),
                    ],
                )
            },
        )
    }

    /// Artists from the track artist and the album artist of every track,
    /// grouped by identity key (SEARCH_DESIGN 4.2, critique 21). A combined
    /// credit is split only when every part is also a whole credit in the
    /// library, which keeps AC/DC and Simon & Garfunkel whole. Compilation
    /// labels and unknown artists are left out. The displayed spelling is
    /// the most common one.
    static func makeArtists(from records: [AudioTrackRecord], folder: inout FoldMemo) -> [Artist] {
        var knownKeys: Set<String> = []
        var credits: [String: [ArtistCredit]] = [:]
        for record in records {
            for name in [record.artistName, record.albumArtistName ?? ""] where credits[name] == nil {
                credits[name] = []
                knownKeys.insert(ArtistIdentity.key(for: name))
            }
        }
        for name in credits.keys {
            credits[name] = ArtistCreditParser.parse(name, knownKeys: knownKeys).credits
        }

        struct Group {
            var spellings: [String: Int] = [:]
            var trackIDs: Set<String> = []
            var records: [AudioTrackRecord] = []
        }
        var groups: [String: Group] = [:]
        for record in records {
            let named = (credits[record.artistName] ?? []) + (credits[record.albumArtistName ?? ""] ?? [])
            // Mutated in place: copying a group out and back would copy its
            // sets for every track of a large artist.
            for credit in named where ArtistIdentity.kind(forKey: credit.key) == .artist {
                groups[credit.key, default: Group()].spellings[credit.name, default: 0] += 1
                if groups[credit.key, default: Group()].trackIDs.insert(record.trackID).inserted {
                    groups[credit.key, default: Group()].records.append(record)
                }
            }
        }

        return groups.keys.sorted().compactMap { key in
            guard let group = groups[key],
                  let name = group.spellings.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value })?.key
            else {
                return nil
            }
            let ordered = group.records.sorted { lhs, rhs in
                if lhs.albumID != rhs.albumID {
                    let order = lhs.albumTitle.localizedStandardCompare(rhs.albumTitle)
                    return order == .orderedSame ? lhs.albumID < rhs.albumID : order == .orderedAscending
                }
                return AudioTrackRecord.isInAlbumOrder(lhs, rhs)
            }
            return Artist(
                reference: ArtistReference(key: key, name: name, serverID: nil),
                fields: [SearchFieldText(role: .name, units: folder.fold(name))],
                trackIDs: ordered.map(\.trackID),
                albumCount: Set(ordered.map(\.albumID)).count,
                artworkTrackID: ordered.first(where: \.hasEmbeddedArtwork)?.trackID ?? ordered.first?.trackID,
            )
        }
    }
}
