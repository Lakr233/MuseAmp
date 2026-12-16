//
//  SearchTypes.swift
//  MuseAmp
//
//  Stand-in for the engine branch, which owns this folder: its version of
//  this file replaces this one when the two branches are merged.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

// MARK: - Query and text

nonisolated struct SearchQuery: Hashable, Sendable {
    /// Trimmed, as typed.
    let text: String
    /// Identity for history and caching.
    let foldedKey: String

    /// Nil when nothing is left after folding.
    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = StandInFolding.fold(trimmed).units
        guard !key.isEmpty else { return nil }
        self.text = trimmed
        foldedKey = String(key)
    }
}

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

// MARK: - Sections and rows

nonisolated enum SearchScope: String, CaseIterable, Hashable, Sendable {
    case all
    case songs
    case albums
    case artists
    case playlists
    case lyrics
}

nonisolated enum SearchSectionKind: String, Hashable, Sendable {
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
}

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

nonisolated struct ArtistReference: Hashable, Sendable {
    let key: String
    let name: String
    let serverID: String?
}

nonisolated struct ArtistSearchHit: Hashable, Sendable {
    let artist: ArtistReference
    let name: HighlightedText
    let albumCount: Int
    let trackCount: Int
    /// For Play and Shuffle Play.
    let trackIDs: [String]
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
    /// Stable inside one song.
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
    let artworkURL: String?
}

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

// MARK: - State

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
        guard query != nil, hasAnswer, sections.isEmpty else { return false }
        switch activity {
        case .none, .serverFailed, .offline: return true
        case .preparingLyrics, .searchingServer: return false
        }
    }
}

// MARK: - Lyrics snippets

nonisolated enum LyricsSnippetBuilder {
    /// Removes words (or characters, in scripts written without spaces) from
    /// the front so that at most `maximumLeadingCharacters` composed
    /// characters precede the first highlight, adds "…" and shifts the
    /// ranges. Unchanged when the first highlight is close enough already.
    static func truncatingFront(_ text: HighlightedText, maximumLeadingCharacters: Int) -> HighlightedText {
        guard let first = text.ranges.first else { return text }
        let string = text.text
        let utf16 = string.utf16
        guard let highlightStart = utf16.index(utf16.startIndex, offsetBy: first.location, limitedBy: utf16.endIndex),
              string.distance(from: string.startIndex, to: highlightStart) > maximumLeadingCharacters
        else { return text }
        var cut = string.index(highlightStart, offsetBy: -max(0, maximumLeadingCharacters), limitedBy: string.startIndex)
            ?? string.startIndex
        if let character = string[cut...].first, character.isASCII {
            var index = cut
            while index > string.startIndex, index < highlightStart, !string[string.index(before: index)].isWhitespace {
                index = string.index(after: index)
            }
            cut = index
        }
        while cut < highlightStart, string[cut].isWhitespace {
            cut = string.index(after: cut)
        }
        guard cut > string.startIndex else { return text }
        let shift = 1 - utf16.distance(from: utf16.startIndex, to: cut)
        return HighlightedText(
            text: "…" + string[cut...],
            ranges: text.ranges.map { NSRange(location: $0.location + shift, length: $0.length) },
        )
    }
}

// MARK: - Folding

/// Enough folding to look at real rows: script, case, width and diacritics.
nonisolated enum StandInFolding {
    struct Folded: Sendable {
        var units: [Character] = []
        var sources: [NSRange] = []
    }

    static func fold(_ text: String) -> Folded {
        var folded = Folded()
        var location = 0
        for character in text {
            let length = character.utf16.count
            defer { location += length }
            guard character.isLetter || character.isNumber || character.unicodeScalars.contains(where: \.properties.isEmoji)
            else { continue }
            for unit in ChineseScriptSearchNormalizer.canonicalSearchKey(String(character)) {
                folded.units.append(unit)
                folded.sources.append(NSRange(location: location, length: length))
            }
        }
        return folded
    }

    static func ranges(of needle: [Character], in folded: Folded) -> [NSRange] {
        guard !needle.isEmpty, folded.units.count >= needle.count else { return [] }
        var ranges: [NSRange] = []
        var index = 0
        while index + needle.count <= folded.units.count {
            guard folded.units[index] == needle[0], Array(folded.units[index ..< index + needle.count]) == needle else {
                index += 1
                continue
            }
            ranges.append(NSUnionRange(folded.sources[index], folded.sources[index + needle.count - 1]))
            index += needle.count
        }
        return ranges
    }
}
