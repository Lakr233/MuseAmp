//
//  LibraryReferences.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// Where a cover comes from. Server covers are kept as cover art IDs and
/// signed only when shown: a stored URL would carry the user name and a
/// token.
nonisolated enum ArtworkReference: Hashable, Sendable {
    /// The file in the artwork cache for this track.
    case localTrack(trackID: String)
    case server(coverArtID: String)
    /// A URL from an answer of this session, or one saved before cover IDs
    /// existed (playlist entries). Never written to the catalog cache.
    case legacyURL(String)

    init?(artwork: Artwork?) {
        if let coverArtID = artwork?.coverArtID?.nilIfEmpty {
            self = .server(coverArtID: coverArtID)
        } else if let url = artwork?.url?.nilIfEmpty {
            self = .legacyURL(url)
        } else {
            return nil
        }
    }

    /// The URL to load now, or nil when nothing can be shown.
    func displayURL(paths: LibraryPaths, apiClient: APIClient, size: Int) -> URL? {
        switch self {
        case let .localTrack(trackID):
            paths.artworkCacheURL(for: trackID)
        case let .server(coverArtID):
            apiClient.artworkURL(coverArtID: coverArtID, width: size, height: size)
        case let .legacyURL(url):
            apiClient.mediaURL(from: url, width: size, height: size)
        }
    }
}

/// An artist as navigation and search name it.
nonisolated struct ArtistReference: Hashable, Sendable {
    /// `ArtistIdentity` key; "" for an unknown artist.
    let key: String
    /// Spelling to display.
    let name: String
    /// The artist's ID on the current server, when known.
    let serverID: String?

    init(key: String, name: String, serverID: String?) {
        self.key = key
        self.name = name
        self.serverID = serverID
    }

    init(name: String, serverID: String? = nil) {
        self.init(key: ArtistIdentity.key(for: name), name: name, serverID: serverID)
    }

    init(credit: ArtistCredit, serverID: String?) {
        self.init(key: credit.key, name: credit.name, serverID: serverID)
    }
}

/// What an album page is opened with: the album ID when known, else the
/// song it was reached from, plus what the opener already shows (title,
/// artist, cover) so the page has a header at once.
///
/// Two references to the same album are equal whatever their hints, so the
/// same album always gives the same page.
nonisolated struct AlbumReference: Hashable, Sendable {
    /// Nil only when just a song is known. "unknown" is the album of
    /// imported files without an album ID: it opens from the library only.
    let albumID: String?
    let songID: String?
    let title: String
    let artistName: String
    let artwork: ArtworkReference?
    /// Rows to emphasise; the song it was opened from by default.
    let highlightSongIDs: [String]

    init(
        albumID: String?,
        songID: String? = nil,
        title: String = "",
        artistName: String = "",
        artwork: ArtworkReference? = nil,
        highlightSongIDs: [String]? = nil,
    ) {
        let songID = songID?.nilIfEmpty
        self.albumID = albumID?.nilIfEmpty
        self.songID = songID
        self.title = title
        self.artistName = artistName
        self.artwork = artwork
        self.highlightSongIDs = highlightSongIDs ?? songID.map { [$0] } ?? []
    }

    /// Album ID, else the song; what equality and hashing use.
    var identity: String {
        if let albumID {
            return "album:\(albumID)"
        }
        return "song:\(songID ?? "")"
    }

    /// Whether the reference names anything that can be opened.
    var isOpenable: Bool {
        albumID != nil || songID != nil
    }

    /// The album of imported files without an album ID ("unknown"), or an
    /// empty album ID: shown from the library only, never asked of the
    /// server.
    var isLocalOnly: Bool {
        guard let albumID else {
            return false
        }
        return !albumID.isKnownAlbumID
    }

    /// The same reference with the album ID found later (from a song).
    func resolving(albumID resolvedAlbumID: String?) -> AlbumReference {
        guard albumID == nil, let resolvedAlbumID = resolvedAlbumID?.nilIfEmpty else {
            return self
        }
        return AlbumReference(
            albumID: resolvedAlbumID,
            songID: songID,
            title: title,
            artistName: artistName,
            artwork: artwork,
            highlightSongIDs: highlightSongIDs,
        )
    }

    static func == (lhs: AlbumReference, rhs: AlbumReference) -> Bool {
        lhs.identity == rhs.identity
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(identity)
    }
}

// MARK: - Building references from what each screen holds

nonisolated extension AlbumReference {
    /// A server album, from search or an artist's list.
    init(album: CatalogAlbum, highlightSongIDs: [String] = []) {
        self.init(
            albumID: album.id,
            title: album.attributes.name,
            artistName: album.attributes.artistName,
            artwork: ArtworkReference(artwork: album.attributes.artwork),
            highlightSongIDs: highlightSongIDs,
        )
    }

    /// A server song, from search: its album when the answer names one.
    init(song: CatalogSong) {
        let album = song.relationships?.albums?.data.first
        self.init(
            albumID: album?.id,
            songID: song.id,
            title: song.attributes.albumName ?? album?.attributes.name ?? "",
            artistName: song.relationships?.albumArtists?.data.first?.attributes.name
                ?? song.attributes.artistName,
            artwork: ArtworkReference(artwork: song.attributes.artwork ?? album?.attributes.artwork),
        )
    }

    /// A library album row.
    init(album: AlbumGroup, highlightSongIDs: [String] = []) {
        self.init(
            albumID: album.albumID,
            title: album.albumTitle,
            artistName: album.artistName,
            artwork: album.artworkTrackID.map { .localTrack(trackID: $0) },
            highlightSongIDs: highlightSongIDs,
        )
    }

    /// A library song.
    init(track: AudioTrackRecord) {
        self.init(
            albumID: track.albumID,
            songID: track.trackID,
            title: track.albumTitle,
            artistName: track.albumArtistName.nilIfEmpty ?? track.artistName,
            artwork: track.hasEmbeddedArtwork ? .localTrack(trackID: track.trackID) : nil,
        )
    }

    /// A row of the Songs list. The row carries no artwork flag; the page
    /// reads the library cover at once, so the hint is left out.
    init(songRow row: LibrarySongRow) {
        self.init(
            albumID: row.albumID,
            songID: row.trackID,
            title: row.albumTitle,
            artistName: row.artistName,
        )
    }

    /// A playlist entry; the library's album wins when the song is there.
    init(entry: PlaylistEntry) {
        self.init(
            albumID: entry.albumID,
            songID: entry.trackID,
            title: entry.albumTitle ?? "",
            artistName: entry.artistName,
            artwork: entry.artworkURL?.nilIfEmpty.map { .legacyURL($0) },
        )
    }

    /// The song playing or queued.
    init(playbackTrack track: PlaybackTrack) {
        self.init(
            albumID: track.albumID,
            songID: track.id,
            title: track.albumName ?? "",
            artistName: track.artistName,
        )
    }

    /// A download in the queue.
    init(downloadTask task: ActiveDownloadTask) {
        self.init(
            albumID: task.albumID,
            songID: task.trackID,
            title: task.albumName ?? "",
            artistName: task.artistName,
            artwork: task.artworkURL.map { .legacyURL($0.absoluteString) },
        )
    }
}

// MARK: - Catalog state

/// Whether server data can be asked for now.
nonisolated enum CatalogAvailability: Hashable, Sendable {
    /// No server is set up.
    case notConfigured
    /// The system has not reported a network path yet.
    case unknown
    /// The system reports no network path.
    case offline
    /// A network exists, but the server did not answer.
    case unreachable
    case available
}

/// Which sources an album page was built from.
nonisolated enum CatalogSource: Hashable, Sendable {
    /// Only what the opener passed (title, artist, cover).
    case hints
    case library
    /// The catalog cache on disk.
    case stored
    /// A server answer of this session.
    case server
}

nonisolated enum CatalogRefreshPolicy: Hashable, Sendable {
    /// Library and stored data only (menus, CarPlay, library changes).
    case never
    /// Ask the server when the stored copy is older than
    /// `CatalogCachePolicy.staleAfter`, or missing.
    case ifStale
    /// Ask the server now (pull to refresh, Try Again).
    case always
}

/// What the server step of an update did.
nonisolated enum CatalogRefreshOutcome: Hashable, Sendable {
    /// The server answered and the page changed.
    case updated
    /// The server answered with what was already shown.
    case unchanged
    /// Subsonic error 70 for this album or song.
    case notFound
    /// No answer; the page keeps what it showed. The value says why.
    case failed(CatalogAvailability)
    /// Not asked: fresh enough, local only, or `.never`.
    case skipped
}

// MARK: - Resolved album

nonisolated struct ResolvedAlbumTrack: Hashable, Sendable, Identifiable {
    /// The row identity: song ID and occurrence, never the position, so an
    /// inserted row does not rename the rows after it.
    var id: String {
        "\(songID)#\(occurrence)"
    }

    let songID: String
    /// 0 for the first time a song appears in the album, 1 for the second.
    let occurrence: Int
    var title: String
    var artistName: String
    var credits: [ArtistReference]
    var discNumber: Int?
    var trackNumber: Int?
    var durationSeconds: Double?
    var isExplicit: Bool
    /// The song has a library row and its file exists: it plays now.
    var isDownloaded: Bool
    /// The song's own cover: its embedded artwork, else the server's.
    var artwork: ArtworkReference?
    var localRecord: AudioTrackRecord?
    /// The server's song (live or stored), for download requests.
    var catalogSong: CatalogSong?
}

nonisolated struct ResolvedAlbum: Hashable, Sendable {
    let reference: AlbumReference
    var albumID: String?
    /// "" when only the "Unknown Album" placeholder is known; see
    /// `displayTitle`.
    var title: String
    /// "" for an unknown artist; see `displayArtistLine`.
    var artistLine: String
    /// Tappable owners; empty for compilations and an unknown artist.
    var artists: [ArtistReference]
    var isCompilation: Bool
    var artwork: ArtworkReference?
    var year: Int?
    var genre: String?
    var tracks: [ResolvedAlbumTrack]
    /// The server's own song count for the album, when known.
    var serverTrackCount: Int?
    /// Nil until the server has answered for this album, in this session or
    /// in a stored answer.
    var serverState: CatalogEntityState?
    var availability: CatalogAvailability
    var sources: Set<CatalogSource>
    /// Nil while the server step of this update is still running; set on the
    /// last snapshot of each update.
    var refresh: CatalogRefreshOutcome?

    var downloadedCount: Int {
        tracks.reduce(0) { $1.isDownloaded ? $0 + 1 : $0 }
    }

    var isPlayable: Bool {
        downloadedCount > 0
    }

    /// Seconds of the rows with a known duration.
    var totalDurationSeconds: Double {
        tracks.reduce(0) { $0 + ($1.durationSeconds ?? 0) }
    }

    var displayTitle: String {
        title.nilIfEmpty ?? String(localized: "Unknown Album")
    }

    var displayArtistLine: String {
        if isCompilation {
            return AlbumArtistResolver.variousArtistsName
        }
        return artistLine.nilIfEmpty ?? String(localized: "Unknown Artist")
    }
}
