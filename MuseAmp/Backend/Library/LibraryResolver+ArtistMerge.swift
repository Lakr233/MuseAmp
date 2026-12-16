//
//  LibraryResolver+ArtistMerge.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// An album row of the artist page: a library album, a server album, or
/// both when the IDs match.
nonisolated struct ResolvedArtistAlbum: Hashable, Sendable, Identifiable {
    /// The album ID.
    let id: String
    var title: String
    var artistName: String
    var year: Int?
    var artwork: ArtworkReference?
    /// Library songs of the album, each of which plays now. 0 for an album
    /// that is only on the server.
    var downloadedTrackCount: Int
    var serverTrackCount: Int?
    var addedAt: Date?
    var isCompilation: Bool

    var isServerOnly: Bool {
        downloadedTrackCount == 0
    }

    /// What the row counts: the server's number when it knows more.
    var displayTrackCount: Int {
        max(serverTrackCount ?? 0, downloadedTrackCount)
    }

    var displayTitle: String {
        LibraryPlaceholders.isUnknownAlbumTitle(title) ? String(localized: "Unknown Album") : title
    }

    var reference: AlbumReference {
        AlbumReference(albumID: id, title: title, artistName: artistName, artwork: artwork)
    }

    init(
        id: String,
        title: String,
        artistName: String,
        year: Int? = nil,
        artwork: ArtworkReference? = nil,
        downloadedTrackCount: Int,
        serverTrackCount: Int? = nil,
        addedAt: Date? = nil,
        isCompilation: Bool = false,
    ) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.year = year
        self.artwork = artwork
        self.downloadedTrackCount = downloadedTrackCount
        self.serverTrackCount = serverTrackCount
        self.addedAt = addedAt
        self.isCompilation = isCompilation
    }

    init(library album: AlbumGroup) {
        self.init(
            id: album.albumID,
            title: album.albumTitle,
            artistName: album.albumArtistName?.nilIfEmpty ?? album.artistName,
            year: album.year,
            artwork: album.artworkTrackID.map { .localTrack(trackID: $0) },
            downloadedTrackCount: album.trackCount,
            addedAt: album.latestAddedAt ?? album.latestModifiedAt,
            isCompilation: album.isCompilation,
        )
    }

    init(server record: CatalogAlbumRecord) {
        self.init(
            id: record.albumID,
            title: record.title,
            artistName: record.artistName,
            year: record.year,
            artwork: record.coverArtID?.nilIfEmpty.map { .server(coverArtID: $0) },
            downloadedTrackCount: 0,
            serverTrackCount: record.songCount,
        )
    }
}

/// One artist ID on the current server, from the catalog cache or from an
/// answer of this session.
nonisolated struct ArtistServerEntry: Hashable, Sendable {
    let artistID: String
    var name: String
    var coverArtID: String?
    /// The server's album list. Complete only after a `getArtist` answer.
    var albums: [CatalogAlbumRecord]
    var isComplete: Bool
    var state: CatalogEntityState
    /// When the last full answer was requested; nil for a stub.
    var fetchedAt: Date?

    init(
        artistID: String,
        name: String,
        coverArtID: String? = nil,
        albums: [CatalogAlbumRecord] = [],
        isComplete: Bool = false,
        state: CatalogEntityState = .present,
        fetchedAt: Date? = nil,
    ) {
        self.artistID = artistID
        self.name = name
        self.coverArtID = coverArtID
        self.albums = albums
        self.isComplete = isComplete
        self.state = state
        self.fetchedAt = fetchedAt
    }

    init(stored: CatalogStoredArtist) {
        let artist = stored.artist
        self.init(
            artistID: artist.record.artistID,
            name: artist.record.name,
            coverArtID: artist.record.coverArtID,
            albums: artist.albumIDs.compactMap { stored.albums[$0]?.record },
            isComplete: artist.completeness == .complete,
            state: artist.state,
            fetchedAt: artist.fetchedAt,
        )
    }

    init(cached artist: CatalogCachedArtist) {
        self.init(
            artistID: artist.record.artistID,
            name: artist.record.name,
            coverArtID: artist.record.coverArtID,
            isComplete: false,
            state: artist.state,
            fetchedAt: artist.fetchedAt,
        )
    }

    /// A `getArtist` answer of this session.
    init(answer artist: CatalogArtist, requestedAt: Date) {
        let albums = CatalogRecordMapper.albums(of: artist)
        self.init(
            artistID: artist.id,
            name: artist.attributes.name,
            coverArtID: artist.attributes.artwork?.coverArtID,
            albums: albums ?? [],
            isComplete: albums != nil,
            state: .present,
            fetchedAt: requestedAt,
        )
    }

    static func notFound(artistID: String, name: String, requestedAt: Date) -> ArtistServerEntry {
        ArtistServerEntry(artistID: artistID, name: name, state: .notFound, fetchedAt: requestedAt)
    }

    func isStale(now: Date) -> Bool {
        CatalogCachePolicy.isStale(fetchedAt: fetchedAt, now: now)
    }
}

/// Everything the artist page shows, merged from the library, stored
/// server data and answers of this session (DATA 11.3).
nonisolated struct ResolvedArtist: Hashable, Sendable {
    let reference: ArtistReference
    /// The library's most frequent spelling, else the server's, else the
    /// opener's. "" for the unknown artist.
    var name: String
    var kind: ArtistKind
    var artwork: ArtworkReference?
    var serverArtistIDs: [String]
    /// Albums credited to the artist, newest first, unknown year last by
    /// date added. Library and server albums matched by ID.
    var ownAlbums: [ResolvedArtistAlbum]
    /// Library albums with a song by the artist, credited to someone else.
    var appearsOn: [ResolvedArtistAlbum]
    /// The first library songs naming the artist, by title.
    var songs: [LibrarySongRow]
    /// Library songs naming the artist (main, also-on and guest).
    var songCount: Int
    var isInLibrary: Bool
    /// `.notFound` only when every server ID asked about is gone, or a name
    /// lookup found none for an artist the library does not have.
    var serverState: CatalogEntityState?
    var availability: CatalogAvailability
    var sources: Set<CatalogSource>
    /// Nil while the server step of an update runs; set on its last
    /// snapshot.
    var refresh: CatalogRefreshOutcome?

    var displayName: String {
        name.nilIfEmpty ?? reference.name.nilIfEmpty ?? String(localized: "Unknown Artist")
    }

    var hasContent: Bool {
        !ownAlbums.isEmpty || !appearsOn.isEmpty || !songs.isEmpty
    }

    /// Play and Shuffle need a song in the library.
    var isPlayable: Bool {
        songCount > 0
    }
}

/// Field and album merging for artist pages (DATA 11.3, UI 4). Pure, so
/// every rule is tested without I/O.
nonisolated enum ArtistMerge {
    static func resolve(
        reference: ArtistReference,
        library: LibraryArtistPage?,
        server entries: [ArtistServerEntry],
        stubAlbums: [CatalogAlbumRecord] = [],
        availability: CatalogAvailability,
        refresh: CatalogRefreshOutcome?,
    ) -> ResolvedArtist {
        let present = entries.filter { $0.state == .present }
        var sources: Set<CatalogSource> = [.hints]
        if library != nil {
            sources.insert(.library)
        }
        if !entries.isEmpty || !stubAlbums.isEmpty {
            sources.insert(.stored)
        }

        let name = library?.artist.name.nilIfEmpty
            ?? present.lazy.compactMap(\.name.nilIfEmpty).first
            ?? reference.name
        let kind = library?.artist.kind ?? ArtistIdentity.kind(forKey: reference.key)

        // The library cover first: it is on the device, so it shows offline,
        // and a server artist image is often a generic placeholder.
        let artwork: ArtworkReference? = library?.artist.artworkTrackID.map { .localTrack(trackID: $0) }
            ?? present.lazy.compactMap(\.coverArtID?.nilIfEmpty).first.map { .server(coverArtID: $0) }

        var serverIDs: [String] = []
        for id in [reference.serverID].compactMap(\.self) + entries.map(\.artistID) where !serverIDs.contains(id) {
            serverIDs.append(id)
        }

        let localOwn = (library?.ownAlbums ?? []).map(ResolvedArtistAlbum.init(library:))
        let localAppearsOn = (library?.appearsOn ?? []).map(ResolvedArtistAlbum.init(library:))
        let ownAlbums = mergeOwnAlbums(
            local: localOwn,
            appearsOnIDs: Set(localAppearsOn.map(\.id)),
            server: serverAlbums(present: present, stubAlbums: stubAlbums),
            artistKey: reference.key,
        )

        let serverState: CatalogEntityState? = if !present.isEmpty {
            .present
        } else if !entries.isEmpty, entries.allSatisfy({ $0.state == .notFound }) {
            .notFound
        } else {
            nil
        }

        return ResolvedArtist(
            reference: reference,
            name: name,
            kind: kind,
            artwork: artwork,
            serverArtistIDs: serverIDs,
            ownAlbums: ownAlbums,
            appearsOn: sortedNewestFirst(localAppearsOn),
            songs: library?.songs ?? [],
            songCount: library.map { $0.artist.songCount + $0.artist.guestSongCount } ?? 0,
            isInLibrary: library != nil,
            serverState: serverState,
            availability: availability,
            sources: sources,
            refresh: refresh,
        )
    }

    /// The server's albums for the artist: the complete lists when any ID
    /// was answered in full, else the stubs stored under its key (critique
    /// 9), so an artist found offline still opens with albums.
    private static func serverAlbums(present: [ArtistServerEntry], stubAlbums: [CatalogAlbumRecord]) -> [CatalogAlbumRecord] {
        let complete = present.filter(\.isComplete)
        let lists = complete.isEmpty ? present.map(\.albums) + [stubAlbums] : complete.map(\.albums)
        var seen: Set<String> = []
        var result: [CatalogAlbumRecord] = []
        for record in lists.joined() where !record.albumID.isEmpty && seen.insert(record.albumID).inserted {
            result.append(record)
        }
        return result
    }

    /// Library albums always; a server album joins unless the library has
    /// it (same ID, as an own album or an appearance) or has an album with
    /// the same title owned by this artist under another ID, which would
    /// show one record twice (UI 7.4). A matched server album only fills
    /// the year, cover and count the library lacks.
    static func mergeOwnAlbums(
        local: [ResolvedArtistAlbum],
        appearsOnIDs: Set<String>,
        server: [CatalogAlbumRecord],
        artistKey: String,
    ) -> [ResolvedArtistAlbum] {
        var albums = local
        var indexByID: [String: Int] = [:]
        for (index, album) in albums.enumerated() where indexByID[album.id] == nil {
            indexByID[album.id] = index
        }
        let localTitleKeys = Set(local.map { ArtistIdentity.key(for: $0.title) }.filter { !$0.isEmpty })
        for record in server {
            if let index = indexByID[record.albumID] {
                if albums[index].year == nil {
                    albums[index].year = record.year
                }
                if albums[index].serverTrackCount == nil {
                    albums[index].serverTrackCount = record.songCount
                }
                if albums[index].artwork == nil, let coverArtID = record.coverArtID?.nilIfEmpty {
                    albums[index].artwork = .server(coverArtID: coverArtID)
                }
                continue
            }
            if appearsOnIDs.contains(record.albumID) {
                continue
            }
            let titleKey = ArtistIdentity.key(for: record.title)
            if !titleKey.isEmpty, localTitleKeys.contains(titleKey),
               ArtistIdentity.key(for: record.artistName) == artistKey
            {
                continue
            }
            indexByID[record.albumID] = albums.count
            albums.append(ResolvedArtistAlbum(server: record))
        }
        return sortedNewestFirst(albums)
    }

    /// Year descending, unknown year last; then date added, newest first;
    /// then title and ID, so the order never depends on the source order.
    static func sortedNewestFirst(_ albums: [ResolvedArtistAlbum]) -> [ResolvedArtistAlbum] {
        albums.sorted { lhs, rhs in
            switch (lhs.year, rhs.year) {
            case let (left?, right?) where left != right:
                return left > right
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            default:
                break
            }
            let leftAdded = lhs.addedAt ?? .distantPast
            let rightAdded = rhs.addedAt ?? .distantPast
            if leftAdded != rightAdded {
                return leftAdded > rightAdded
            }
            if lhs.title != rhs.title {
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }
}
