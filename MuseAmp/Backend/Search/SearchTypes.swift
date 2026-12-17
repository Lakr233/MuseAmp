//
//  SearchTypes.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

// MARK: - Text

/// Text to display with the ranges to highlight.
nonisolated struct HighlightedText: Hashable, Sendable {
    let text: String
    /// UTF-16, sorted, not overlapping.
    let ranges: [NSRange]

    init(text: String, ranges: [NSRange] = []) {
        self.text = text
        self.ranges = ranges
    }
}

// MARK: - Scopes and sections

/// SEARCH_DESIGN 1.3: the scope bar shows every case, in this order.
nonisolated enum SearchScope: String, CaseIterable, Hashable, Sendable {
    case all
    case songs
    case albums
    case artists
    case playlists
    case lyrics
}

nonisolated enum SearchSectionKind: String, CaseIterable, Hashable, Sendable {
    case artists
    case songs
    case albums
    case playlists
    case lyrics
    case serverSongs
    case serverAlbums
    case serverArtists

    var scope: SearchScope {
        switch self {
        case .artists, .serverArtists: .artists
        case .songs, .serverSongs: .songs
        case .albums, .serverAlbums: .albums
        case .playlists: .playlists
        case .lyrics: .lyrics
        }
    }

    var isServer: Bool {
        switch self {
        case .serverSongs, .serverAlbums, .serverArtists: true
        case .artists, .songs, .albums, .playlists, .lyrics: false
        }
    }

    /// Rows the section shows in All (SEARCH_DESIGN 1.5). Lyrics count songs.
    var rowsInAll: Int {
        switch self {
        case .songs, .serverSongs: 5
        case .artists, .albums, .playlists, .lyrics, .serverAlbums, .serverArtists: 3
        }
    }

    /// Most hits a local section lists in its own scope (SEARCH_DESIGN 1.5).
    /// Server sections page instead.
    var rowsInScope: Int {
        switch self {
        case .songs: 500
        case .artists, .albums, .lyrics: 200
        case .playlists, .serverSongs, .serverAlbums, .serverArtists: .max
        }
    }

    /// Order of local sections whose best hits share a band.
    var tieOrder: Int {
        switch self {
        case .artists: 0
        case .songs: 1
        case .albums: 2
        case .playlists: 3
        case .lyrics: 4
        case .serverSongs: 5
        case .serverAlbums: 6
        case .serverArtists: 7
        }
    }

    /// Whether this section belongs on screen in `scope`.
    func isShown(in scope: SearchScope) -> Bool {
        scope == .all || scope == self.scope
    }
}

// MARK: - Hits

nonisolated struct SongSearchHit: Hashable, Sendable {
    let track: AudioTrackRecord
    let title: HighlightedText
    let artist: HighlightedText
    let album: HighlightedText
}

nonisolated struct AlbumSearchHit: Hashable, Sendable {
    let album: AlbumGroup
    let title: HighlightedText
    let artist: HighlightedText
}

/// Play and Shuffle read the queue when chosen, through
/// `artistPlaybackQueue(key:)`, as the Artists list does.
nonisolated struct ArtistSearchHit: Hashable, Sendable {
    let artist: ArtistReference
    let name: HighlightedText
    let albumCount: Int
    let songCount: Int
    let artworkTrackID: String?
}

nonisolated struct PlaylistSearchHit: Hashable, Sendable {
    let playlistID: UUID
    let name: HighlightedText
    let trackCount: Int
    /// Set when only a song inside matched.
    let matchedSong: HighlightedText?
}

nonisolated struct LyricsSnippetLine: Hashable, Sendable {
    /// No ranges: context line.
    let text: HighlightedText
    /// Nil when the lyrics are not synced.
    let time: TimeInterval?
    let isMatch: Bool
}

nonisolated struct LyricsPassage: Hashable, Sendable {
    /// Stable inside one song: the index of the first matched line.
    let index: Int
    /// 1 to 3.
    let lines: [LyricsSnippetLine]

    var startTime: TimeInterval? {
        lines.first(where: \.isMatch)?.time
    }

    /// Matched lines only.
    var copyText: String {
        lines.filter(\.isMatch).map(\.text.text).joined(separator: "\n")
    }

    /// The matched lines run into one line, separated by spaces, with their
    /// highlights: what a result row shows under the song title.
    var matchedLine: HighlightedText {
        var text = ""
        var ranges: [NSRange] = []
        for line in lines where line.isMatch && !line.text.text.isEmpty {
            if !text.isEmpty {
                text += " "
            }
            let offset = text.utf16.count
            text += line.text.text
            ranges += line.text.ranges.map { NSRange(location: $0.location + offset, length: $0.length) }
        }
        return HighlightedText(text: text, ranges: ranges)
    }
}

nonisolated struct LyricsSearchHit: Hashable, Sendable {
    let track: AudioTrackRecord
    let title: HighlightedText
    let artist: HighlightedText
    let best: LyricsPassage
    /// Distinct; empty in scope All.
    let others: [LyricsPassage]
}

/// `CatalogSong` and its siblings compare by ID only, so the wrappers below
/// compare the displayed text too. Diffing relies on that.
nonisolated struct ServerSongHit: Hashable, Sendable {
    let song: CatalogSong
    let title: HighlightedText
    let artist: HighlightedText
    let album: HighlightedText
}

nonisolated struct ServerAlbumHit: Hashable, Sendable {
    let album: CatalogAlbum
    let title: HighlightedText
    let artist: HighlightedText
}

nonisolated struct ServerArtistHit: Hashable, Sendable {
    let artist: ArtistReference
    let name: HighlightedText
    /// A cover ID, or a URL from an older answer; signed when shown.
    let artwork: Artwork?
    let albumCount: Int?
}

// MARK: - Rows

nonisolated enum SearchRow: Hashable, Sendable, Identifiable {
    case song(SongSearchHit)
    case album(AlbumSearchHit)
    case artist(ArtistSearchHit)
    case playlist(PlaylistSearchHit)
    case lyrics(LyricsSearchHit)
    case lyricsPassage(track: AudioTrackRecord, passage: LyricsPassage)
    case moreLyrics(trackID: String, count: Int)
    case serverSong(ServerSongHit)
    case serverAlbum(ServerAlbumHit)
    case serverArtist(ServerArtistHit)

    var id: SearchRowID {
        switch self {
        case let .song(hit): .song(hit.track.trackID)
        case let .album(hit): .album(hit.album.albumID)
        case let .artist(hit): .artist(hit.artist.key)
        case let .playlist(hit): .playlist(hit.playlistID)
        case let .lyrics(hit): .lyrics(hit.track.trackID)
        case let .lyricsPassage(track, passage): .lyricsPassage(track.trackID, passage.index)
        case let .moreLyrics(trackID, _): .moreLyrics(trackID)
        case let .serverSong(hit): .serverSong(hit.song.id)
        case let .serverAlbum(hit): .serverAlbum(hit.album.id)
        case let .serverArtist(hit): .serverArtist(hit.artist.serverID ?? hit.artist.key)
        }
    }

    /// Whether the row is a song or an album whose title, as shown, is the
    /// query itself.
    func hasExactTitle(for query: SearchQuery) -> Bool {
        let title: HighlightedText? = switch self {
        case let .song(hit): hit.title
        case let .album(hit): hit.title
        case let .lyrics(hit): hit.title
        case let .serverSong(hit): hit.title
        case let .serverAlbum(hit): hit.title
        case .artist, .playlist, .lyricsPassage, .moreLyrics, .serverArtist: nil
        }
        return title.map { query.isExactTitle($0.text) } ?? false
    }
}

/// Diffable item identifier. Content changes with the same ID are reconfigured.
nonisolated enum SearchRowID: Hashable, Sendable {
    case song(String)
    case album(String)
    case artist(String)
    case playlist(UUID)
    case lyrics(String)
    case lyricsPassage(String, Int)
    case moreLyrics(String)
    case serverSong(String)
    case serverAlbum(String)
    case serverArtist(String)
}

nonisolated struct SearchResultSection: Hashable, Sendable {
    let kind: SearchSectionKind
    let rows: [SearchRow]
    let canShowAll: Bool
}

// MARK: - Local results

nonisolated enum SearchIndexState: Sendable, Hashable {
    /// Nothing is in memory yet.
    case empty
    /// Titles, artists, albums and playlists are searchable; lyrics are still
    /// being read.
    case metadataReady
    case ready
}

nonisolated struct LocalSearchResults: Sendable, Equatable {
    /// Ordered per SEARCH_DESIGN 1.5. The lyrics section holds one `.lyrics`
    /// row per song; the session adds the passage rows of the Lyrics scope.
    let sections: [SearchResultSection]
    let indexState: SearchIndexState
    /// The fuzzy tier ran because the exact tier found fewer than 3 hits.
    let isFuzzy: Bool
    /// Every song hit, including those a cap or All leaves off screen.
    let songTrackIDs: Set<String>
    /// Every album hit, including those a cap or All leaves off screen.
    let albumIDs: Set<String>

    init(
        sections: [SearchResultSection],
        indexState: SearchIndexState,
        isFuzzy: Bool,
        songTrackIDs: Set<String> = [],
        albumIDs: Set<String> = [],
    ) {
        self.sections = sections
        self.indexState = indexState
        self.isFuzzy = isFuzzy
        self.songTrackIDs = songTrackIDs
        self.albumIDs = albumIDs
    }

    static let empty = LocalSearchResults(sections: [], indexState: .empty, isFuzzy: false)
}

// MARK: - Server results

nonisolated struct ServerSearchResults: Sendable, Equatable {
    var songs: [CatalogSong]
    var albums: [CatalogAlbum]
    var artists: [CatalogArtist]

    init(songs: [CatalogSong] = [], albums: [CatalogAlbum] = [], artists: [CatalogArtist] = []) {
        self.songs = songs
        self.albums = albums
        self.artists = artists
    }

    static let empty = ServerSearchResults()

    var isEmpty: Bool {
        songs.isEmpty && albums.isEmpty && artists.isEmpty
    }
}

// MARK: - Session state

nonisolated enum SearchActivity: Hashable, Sendable {
    case none
    case preparingLyrics
    case searchingServer
    case serverFailed
    case offline
}

nonisolated struct SearchViewState: Equatable, Sendable {
    /// Last confirmed text.
    var text = ""
    /// Nil: show history.
    var query: SearchQuery?
    var scope: SearchScope = .all
    var history: [String] = []
    var sections: [SearchResultSection] = []
    var activity: SearchActivity = .none
    /// False while the first answer for `query` is still on its way.
    var hasAnswer = false

    /// Answered, no rows, nothing pending.
    var isEmptyResult: Bool {
        guard query != nil, hasAnswer, sections.isEmpty else {
            return false
        }
        switch activity {
        case .none, .serverFailed, .offline:
            return true
        case .preparingLyrics, .searchingServer:
            return false
        }
    }
}
