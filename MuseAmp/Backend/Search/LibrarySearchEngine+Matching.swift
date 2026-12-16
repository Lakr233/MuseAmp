//
//  LibrarySearchEngine+Matching.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

/// One search's results plus the lyrics it had to read, for the engine's
/// cache.
nonisolated struct LibrarySearchOutcome: Sendable {
    let results: LocalSearchResults
    let loadedLines: [String: LyricsDisplayLines]
}

/// A matched entity, by its position in the snapshot.
nonisolated struct RankedMatch<Match: Sendable>: Sendable {
    let position: Int
    let match: Match
}

/// A playlist matched by its name or, failing that, by a song inside.
nonisolated struct PlaylistMatch: Sendable {
    let position: Int
    let match: SearchMetadataMatch
    /// Set when only a song inside matched.
    let songIndex: Int?
}

/// Hits of one tier, before ranking and capping.
nonisolated struct LocalHits: Sendable {
    var songs: [RankedMatch<SearchMetadataMatch>] = []
    var lyrics: [RankedMatch<SearchLyricsMatch>] = []
    var albums: [RankedMatch<SearchMetadataMatch>] = []
    var artists: [RankedMatch<SearchMetadataMatch>] = []
    var playlists: [PlaylistMatch] = []

    var count: Int {
        songs.count + lyrics.count + albums.count + artists.count + playlists.count
    }

    mutating func append(_ other: LocalHits) {
        songs += other.songs
        lyrics += other.lyrics
        albums += other.albums
        artists += other.artists
        playlists += other.playlists
    }
}

extension LibrarySearchEngine {
    /// Exact tier first; the fuzzy tier runs only when all local sections
    /// together have fewer than ``fuzzyGate`` exact hits, whatever the scope,
    /// and its hits rank after the exact ones (band 0).
    @concurrent
    nonisolated static func search(
        _ index: LibrarySearchIndex,
        query: SearchQuery,
        scope: SearchScope,
        source: any LibrarySearchSource,
        cachedLines: [String: LyricsDisplayLines],
    ) async throws -> LibrarySearchOutcome {
        var hits = try await collectHits(in: index, query: query, tier: .exact, skipping: nil)
        let isFuzzy = hits.count < fuzzyGate
        if isFuzzy {
            let fuzzy = try await collectHits(in: index, query: query, tier: .fuzzy, skipping: hits)
            hits.append(fuzzy)
        }
        try Task.checkCancellation()
        return try buildResults(
            hits,
            index: index,
            query: query,
            scope: scope,
            isFuzzy: isFuzzy,
            source: source,
            cachedLines: cachedLines,
        )
    }

    /// Matches every entity in `index` at `tier`, leaving out the entities
    /// already in `skipping`. Tracks are matched in parallel chunks.
    nonisolated static func collectHits(
        in index: LibrarySearchIndex,
        query: SearchQuery,
        tier: SearchMatchTier,
        skipping exact: LocalHits?,
    ) async throws -> LocalHits {
        let skipSongs = Set(exact?.songs.map(\.position) ?? [])
        let skipLyrics = Set(exact?.lyrics.map(\.position) ?? [])
        var hits = LocalHits()

        let chunks = chunkRanges(count: index.tracks.count, minimumChunk: 1024)
        try await withThrowingTaskGroup(of: LocalHits.self) { group in
            for range in chunks {
                group.addTask {
                    try matchTracks(
                        in: index,
                        range: range,
                        query: query,
                        tier: tier,
                        skipSongs: skipSongs,
                        skipLyrics: skipLyrics,
                    )
                }
            }
            for try await part in group {
                hits.songs += part.songs
                hits.lyrics += part.lyrics
            }
        }

        let skipAlbums = Set(exact?.albums.map(\.position) ?? [])
        for (position, album) in index.albums.enumerated() where !skipAlbums.contains(position) {
            if let match = SearchMatcher.matchMetadata(album.fields, query: query, tier: tier) {
                hits.albums.append(RankedMatch(position: position, match: match))
            }
        }
        if index.includesArtists {
            let skipArtists = Set(exact?.artists.map(\.position) ?? [])
            for (position, artist) in index.artists.enumerated() where !skipArtists.contains(position) {
                if let match = SearchMatcher.matchMetadata(artist.fields, query: query, tier: tier) {
                    hits.artists.append(RankedMatch(position: position, match: match))
                }
            }
        }
        let skipPlaylists = Set(exact?.playlists.map(\.position) ?? [])
        for (position, playlist) in index.playlists.enumerated() where !skipPlaylists.contains(position) {
            if let match = matchPlaylist(playlist, position: position, query: query, tier: tier) {
                hits.playlists.append(match)
            }
        }
        try Task.checkCancellation()
        return hits
    }

    nonisolated static func matchTracks(
        in index: LibrarySearchIndex,
        range: Range<Int>,
        query: SearchQuery,
        tier: SearchMatchTier,
        skipSongs: Set<Int>,
        skipLyrics: Set<Int>,
    ) throws -> LocalHits {
        var hits = LocalHits()
        let searchesLyrics = query.searchesLyrics && index.hasLyrics
        try index.tracks.withUnsafeBufferPointer { tracks in
            for position in range {
                if (position - range.lowerBound) & 127 == 0 {
                    try Task.checkCancellation()
                }
                let track = tracks[position]
                if !skipSongs.contains(position),
                   let match = SearchMatcher.matchMetadata(track.fields, query: query, tier: tier)
                {
                    hits.songs.append(RankedMatch(position: position, match: match))
                }
                if searchesLyrics, !skipLyrics.contains(position), let lyrics = track.lyrics,
                   let match = SearchMatcher.matchLyrics(lyrics, metadata: track.fields, query: query, tier: tier)
                {
                    hits.lyrics.append(RankedMatch(position: position, match: match))
                }
            }
        }
        return hits
    }

    nonisolated static func matchPlaylist(
        _ playlist: LibrarySearchIndex.PlaylistItem,
        position: Int,
        query: SearchQuery,
        tier: SearchMatchTier,
    ) -> PlaylistMatch? {
        if let match = SearchMatcher.matchMetadata(playlist.fields, query: query, tier: tier) {
            return PlaylistMatch(position: position, match: match, songIndex: nil)
        }
        var best: (index: Int, match: SearchMetadataMatch)?
        for (songIndex, song) in playlist.songs.enumerated() {
            guard let match = SearchMatcher.matchMetadata(song.fields, query: query, tier: tier) else {
                continue
            }
            if best.map({ isRankedBefore(match, $0.match) }) ?? true {
                best = (songIndex, match)
            }
        }
        return best.map { PlaylistMatch(position: position, match: $0.match, songIndex: $0.index) }
    }
}

// MARK: - Ranking and rows

extension LibrarySearchEngine {
    /// Band, quality, fewer edits, share of the field covered
    /// (SEARCH_DESIGN 3.6). Title and ID break the remaining ties.
    nonisolated static func isRankedBefore(_ lhs: SearchMetadataMatch, _ rhs: SearchMetadataMatch) -> Bool {
        if lhs.band != rhs.band {
            return lhs.band > rhs.band
        }
        if lhs.quality != rhs.quality {
            return lhs.quality > rhs.quality
        }
        if lhs.edits != rhs.edits {
            return lhs.edits < rhs.edits
        }
        return lhs.coverage > rhs.coverage
    }

    nonisolated static func isOrderedBefore(
        _ lhs: SearchMetadataMatch, _ lhsTitle: String, _ lhsID: String,
        _ rhs: SearchMetadataMatch, _ rhsTitle: String, _ rhsID: String,
    ) -> Bool {
        if isRankedBefore(lhs, rhs) {
            return true
        }
        if isRankedBefore(rhs, lhs) {
            return false
        }
        return isTitleOrderedBefore(lhsTitle, lhsID, rhsTitle, rhsID)
    }

    /// Lyrics: band, then phrase in one line, phrase across lines, terms in
    /// one line, terms in two lines, terms partly in metadata; then a match
    /// at the start of a line, fewer edits, title and ID.
    nonisolated static func isOrderedBefore(
        _ lhs: SearchLyricsMatch, _ lhsTitle: String, _ lhsID: String,
        _ rhs: SearchLyricsMatch, _ rhsTitle: String, _ rhsID: String,
    ) -> Bool {
        if lhs.band != rhs.band {
            return lhs.band > rhs.band
        }
        if lhs.kind != rhs.kind {
            return lhs.kind > rhs.kind
        }
        if lhs.isAtLineStart != rhs.isAtLineStart {
            return lhs.isAtLineStart
        }
        if lhs.edits != rhs.edits {
            return lhs.edits < rhs.edits
        }
        return isTitleOrderedBefore(lhsTitle, lhsID, rhsTitle, rhsID)
    }

    nonisolated static func isTitleOrderedBefore(_ lhsTitle: String, _ lhsID: String, _ rhsTitle: String, _ rhsID: String) -> Bool {
        let order = lhsTitle.localizedStandardCompare(rhsTitle)
        if order != .orderedSame {
            return order == .orderedAscending
        }
        return lhsID < rhsID
    }

    nonisolated static func buildResults(
        _ hits: LocalHits,
        index: LibrarySearchIndex,
        query: SearchQuery,
        scope: SearchScope,
        isFuzzy: Bool,
        source: any LibrarySearchSource,
        cachedLines: [String: LyricsDisplayLines],
    ) throws -> LibrarySearchOutcome {
        var sections: [(section: SearchResultSection, band: Int)] = []
        func limit(_ kind: SearchSectionKind) -> Int {
            scope == .all ? kind.rowsInAll : kind.rowsInScope
        }
        func append(_ kind: SearchSectionKind, rows: [SearchRow], total: Int, band: Int) {
            guard !rows.isEmpty else {
                return
            }
            let section = SearchResultSection(kind: kind, rows: rows, canShowAll: scope == .all && total > rows.count)
            sections.append((section, band))
        }

        let songs = hits.songs.sorted { lhs, rhs in
            let left = index.tracks[lhs.position].record
            let right = index.tracks[rhs.position].record
            return isOrderedBefore(lhs.match, left.title, left.trackID, rhs.match, right.title, right.trackID)
        }
        if SearchSectionKind.songs.isShown(in: scope), let best = songs.first {
            let rows = songs.prefix(limit(.songs)).map { hit in
                SearchRow.song(songHit(index.tracks[hit.position].record, query: query, isFuzzy: hit.match.isFuzzy))
            }
            append(.songs, rows: rows, total: songs.count, band: best.match.band)
        }

        let albums = hits.albums.sorted { lhs, rhs in
            let left = index.albums[lhs.position].group
            let right = index.albums[rhs.position].group
            return isOrderedBefore(lhs.match, left.albumTitle, left.albumID, rhs.match, right.albumTitle, right.albumID)
        }
        if SearchSectionKind.albums.isShown(in: scope), let best = albums.first {
            let rows = albums.prefix(limit(.albums)).map { hit in
                SearchRow.album(albumHit(index.albums[hit.position].group, query: query, isFuzzy: hit.match.isFuzzy))
            }
            append(.albums, rows: rows, total: albums.count, band: best.match.band)
        }

        if index.includesArtists, SearchSectionKind.artists.isShown(in: scope) {
            let artists = hits.artists.sorted { lhs, rhs in
                let left = index.artists[lhs.position].reference
                let right = index.artists[rhs.position].reference
                return isOrderedBefore(lhs.match, left.name, left.key, rhs.match, right.name, right.key)
            }
            if let best = artists.first {
                let rows = artists.prefix(limit(.artists)).map { hit in
                    let artist = index.artists[hit.position]
                    return SearchRow.artist(ArtistSearchHit(
                        artist: artist.reference,
                        name: SearchMatcher.highlight(artist.reference.name, query: query, allowsFuzzy: hit.match.isFuzzy),
                        albumCount: artist.albumCount,
                        trackCount: artist.trackIDs.count,
                        trackIDs: artist.trackIDs,
                        artworkTrackID: artist.artworkTrackID,
                    ))
                }
                append(.artists, rows: rows, total: artists.count, band: best.match.band)
            }
        }

        let playlists = hits.playlists.sorted { lhs, rhs in
            let left = index.playlists[lhs.position]
            let right = index.playlists[rhs.position]
            return isOrderedBefore(lhs.match, left.name, left.id.uuidString, rhs.match, right.name, right.id.uuidString)
        }
        if SearchSectionKind.playlists.isShown(in: scope), let best = playlists.first {
            let rows = playlists.prefix(limit(.playlists)).map { hit in
                SearchRow.playlist(playlistHit(index.playlists[hit.position], match: hit, query: query))
            }
            append(.playlists, rows: rows, total: playlists.count, band: best.match.band)
        }

        var loadedLines: [String: LyricsDisplayLines] = [:]
        if SearchSectionKind.lyrics.isShown(in: scope), !hits.lyrics.isEmpty {
            let lyrics = hits.lyrics.sorted { lhs, rhs in
                let left = index.tracks[lhs.position].record
                let right = index.tracks[rhs.position].record
                return isOrderedBefore(lhs.match, left.title, left.trackID, rhs.match, right.title, right.trackID)
            }
            var rows: [SearchRow] = []
            for hit in lyrics where rows.count < limit(.lyrics) {
                try Task.checkCancellation()
                let track = index.tracks[hit.position]
                let trackID = track.record.trackID
                let lines = cachedLines[trackID] ?? loadedLines[trackID]
                    ?? LyricsSnippetBuilder.displayLines(fromLyrics: source.lyrics(for: trackID))
                if cachedLines[trackID] == nil {
                    loadedLines[trackID] = lines
                }
                if let row = lyricsHit(track, lines: lines, match: hit.match, query: query, scope: scope) {
                    rows.append(.lyrics(row))
                }
            }
            if let best = lyrics.first {
                append(.lyrics, rows: rows, total: lyrics.count, band: best.match.band)
            }
        }

        let ordered = sections.sorted { lhs, rhs in
            lhs.band != rhs.band ? lhs.band > rhs.band : lhs.section.kind.tieOrder < rhs.section.kind.tieOrder
        }
        let results = LocalSearchResults(
            sections: ordered.map(\.section),
            indexState: index.state,
            isFuzzy: isFuzzy,
            songTrackIDs: Set(songs.map { index.tracks[$0.position].record.trackID }),
            albumIDs: Set(albums.map { index.albums[$0.position].group.albumID }),
        )
        return LibrarySearchOutcome(results: results, loadedLines: loadedLines)
    }

    /// Titles pass through `sanitizedTrackTitle` as everywhere else; the
    /// ranges are computed on the displayed text, so a match in a removed
    /// suffix finds the song but shows no highlight.
    nonisolated static func songHit(_ record: AudioTrackRecord, query: SearchQuery, isFuzzy: Bool) -> SongSearchHit {
        SongSearchHit(
            track: record,
            title: SearchMatcher.highlight(record.title.sanitizedTrackTitle, query: query, allowsFuzzy: isFuzzy),
            artist: SearchMatcher.highlight(record.artistName, query: query, allowsFuzzy: isFuzzy),
            album: SearchMatcher.highlight(record.albumTitle, query: query, allowsFuzzy: isFuzzy),
        )
    }

    nonisolated static func albumHit(_ album: AlbumGroup, query: SearchQuery, isFuzzy: Bool) -> AlbumSearchHit {
        AlbumSearchHit(
            album: album,
            title: SearchMatcher.highlight(album.albumTitle, query: query, allowsFuzzy: isFuzzy),
            artist: SearchMatcher.highlight(album.artistName, query: query, allowsFuzzy: isFuzzy),
        )
    }

    nonisolated static func playlistHit(
        _ playlist: LibrarySearchIndex.PlaylistItem,
        match: PlaylistMatch,
        query: SearchQuery,
    ) -> PlaylistSearchHit {
        let isFuzzy = match.match.isFuzzy
        let matchedSong = match.songIndex.map { songIndex in
            SearchMatcher.highlight(playlist.songs[songIndex].title.sanitizedTrackTitle, query: query, allowsFuzzy: isFuzzy)
        }
        return PlaylistSearchHit(
            playlistID: playlist.id,
            name: matchedSong == nil
                ? SearchMatcher.highlight(playlist.name, query: query, allowsFuzzy: isFuzzy)
                : HighlightedText(text: playlist.name),
            trackCount: playlist.songs.count,
            matchedSong: matchedSong,
        )
    }

    /// The best passage, and in the Lyrics scope the other distinct ones.
    /// Lines are read again as Now Playing shows them and folded afresh, so
    /// a file rewritten since the index read it still yields its own lines
    /// (or no row, if it no longer matches).
    nonisolated static func lyricsHit(
        _ track: LibrarySearchIndex.Track,
        lines: LyricsDisplayLines,
        match: SearchLyricsMatch,
        query: SearchQuery,
        scope: SearchScope,
    ) -> LyricsSearchHit? {
        let tier: SearchMatchTier = match.band == 0 ? .fuzzy : .exact
        // Passage rows are identified by their first line, so two passages
        // starting on one line keep the better one.
        var startLines: Set<Int> = []
        let passages = LyricsSnippetBuilder.passages(in: lines, query: query, metadata: track.fields, tier: tier)
            .filter { startLines.insert($0.index).inserted }
        guard let best = passages.first else {
            return nil
        }
        let isFuzzy = tier == .fuzzy
        return LyricsSearchHit(
            track: track.record,
            title: SearchMatcher.highlight(track.record.title.sanitizedTrackTitle, query: query, allowsFuzzy: isFuzzy),
            artist: SearchMatcher.highlight(track.record.artistName, query: query, allowsFuzzy: isFuzzy),
            best: best,
            others: scope == .lyrics ? Array(passages.dropFirst()) : [],
        )
    }
}
