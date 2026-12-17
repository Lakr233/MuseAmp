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
    /// For a playlist: set when only a song inside matched.
    var songIndex: Int?
}

/// Hits of one tier, before ranking and capping.
nonisolated struct LocalHits: Sendable {
    var songs: [RankedMatch<SearchMetadataMatch>] = []
    var lyrics: [RankedMatch<SearchLyricsMatch>] = []
    var albums: [RankedMatch<SearchMetadataMatch>] = []
    var artists: [RankedMatch<SearchMetadataMatch>] = []
    var playlists: [RankedMatch<SearchMetadataMatch>] = []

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
        let skipArtists = Set(exact?.artists.map(\.position) ?? [])
        for (position, artist) in index.artists.enumerated() where !skipArtists.contains(position) {
            if let match = SearchMatcher.matchMetadata(artist.fields, query: query, tier: tier) {
                hits.artists.append(RankedMatch(position: position, match: match))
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

    /// A playlist matched by its name or, failing that, by its best song.
    nonisolated static func matchPlaylist(
        _ playlist: LibrarySearchIndex.PlaylistItem,
        position: Int,
        query: SearchQuery,
        tier: SearchMatchTier,
    ) -> RankedMatch<SearchMetadataMatch>? {
        if let match = SearchMatcher.matchMetadata(playlist.fields, query: query, tier: tier) {
            return RankedMatch(position: position, match: match)
        }
        var best: RankedMatch<SearchMetadataMatch>?
        for (songIndex, song) in playlist.songs.enumerated() {
            guard let match = SearchMatcher.matchMetadata(song.fields, query: query, tier: tier) else {
                continue
            }
            if best.map({ SearchMetadataMatch.ranks(match, before: $0.match) ?? false }) ?? true {
                best = RankedMatch(position: position, match: match, songIndex: songIndex)
            }
        }
        return best
    }
}

// MARK: - Ranking and rows

extension LibrarySearchEngine {
    /// Title, then ID: the order of hits that rank alike.
    nonisolated static func isTitleOrderedBefore(_ lhsTitle: String, _ lhsID: String, _ rhsTitle: String, _ rhsID: String) -> Bool {
        let order = lhsTitle.localizedStandardCompare(rhsTitle)
        if order != .orderedSame {
            return order == .orderedAscending
        }
        return lhsID < rhsID
    }

    /// `ranked` with the elements titled exactly as the query first; both
    /// parts keep their order.
    nonisolated static func exactTitlesFirst<Element>(_ ranked: [Element], isExactTitle: (Element) -> Bool) -> [Element] {
        ranked.filter(isExactTitle) + ranked.filter { !isExactTitle($0) }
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
        // Ranks `hits`, ties by title and ID, puts the hits `leads` picks
        // first, and adds up to the scope's cap of rows; `row` returns nil
        // for a hit it cannot show.
        func add<Match: SearchMatchRanking>(
            _ kind: SearchSectionKind,
            _ hits: [RankedMatch<Match>],
            key: (Int) -> (String, String),
            leads: (Int) -> Bool = { _ in false },
            row: (RankedMatch<Match>) throws -> SearchRow?,
        ) rethrows {
            guard kind.isShown(in: scope), !hits.isEmpty else {
                return
            }
            let sorted = hits.sorted { lhs, rhs in
                if let ranks = Match.ranks(lhs.match, before: rhs.match) {
                    return ranks
                }
                let (left, right) = (key(lhs.position), key(rhs.position))
                return isTitleOrderedBefore(left.0, left.1, right.0, right.1)
            }
            let ranked = exactTitlesFirst(sorted) { leads($0.position) }
            let limit = scope == .all ? kind.rowsInAll : kind.rowsInScope
            var rows: [SearchRow] = []
            for hit in ranked where rows.count < limit {
                if let row = try row(hit) {
                    rows.append(row)
                }
            }
            if !rows.isEmpty {
                let section = SearchResultSection(kind: kind, rows: rows, canShowAll: scope == .all && ranked.count > rows.count)
                sections.append((section, sorted[0].match.band))
            }
        }
        let trackKey = { (position: Int) in (index.tracks[position].record.title, index.tracks[position].record.trackID) }

        add(.songs, hits.songs, key: trackKey) { hit in
            .song(songHit(index.tracks[hit.position].record, query: query, isFuzzy: hit.match.isFuzzy))
        }
        add(.albums, hits.albums, key: { position in
            (index.albums[position].group.albumTitle, index.albums[position].group.albumID)
        }) { hit in
            .album(albumHit(index.albums[hit.position].group, query: query, isFuzzy: hit.match.isFuzzy))
        }
        add(.artists, hits.artists, key: { position in
            (index.artists[position].reference.name, index.artists[position].reference.key)
        }) { hit in
            let artist = index.artists[hit.position]
            return .artist(ArtistSearchHit(
                artist: artist.reference,
                name: SearchMatcher.highlight(artist.reference.name, query: query, allowsFuzzy: hit.match.isFuzzy),
                albumCount: artist.albumCount,
                songCount: artist.songCount,
                artworkTrackID: artist.artworkTrackID,
            ))
        }
        add(.playlists, hits.playlists, key: { position in
            (index.playlists[position].name, index.playlists[position].id.uuidString)
        }) { hit in
            .playlist(playlistHit(index.playlists[hit.position], match: hit, query: query))
        }

        var loadedLines: [String: LyricsDisplayLines] = [:]
        // A song named exactly as the query leads the songs its lyrics found.
        let exactTitles: Set<Int> = SearchSectionKind.lyrics.isShown(in: scope)
            ? Set(hits.lyrics.lazy.map(\.position).filter { position in
                query.isExactTitle(index.tracks[position].record.title.sanitizedTrackTitle)
            })
            : []
        try add(.lyrics, hits.lyrics, key: trackKey, leads: exactTitles.contains) { hit in
            try Task.checkCancellation()
            let track = index.tracks[hit.position]
            let trackID = track.record.trackID
            let lines = cachedLines[trackID] ?? loadedLines[trackID]
                ?? LyricsSnippetBuilder.displayLines(fromLyrics: source.lyrics(for: trackID))
            if cachedLines[trackID] == nil {
                loadedLines[trackID] = lines
            }
            return lyricsHit(track, lines: lines, match: hit.match, query: query, scope: scope).map { .lyrics($0) }
        }

        let ordered = sections.sorted { lhs, rhs in
            lhs.band != rhs.band ? lhs.band > rhs.band : lhs.section.kind.tieOrder < rhs.section.kind.tieOrder
        }
        let results = LocalSearchResults(
            sections: ordered.map(\.section),
            indexState: index.state,
            isFuzzy: isFuzzy,
            songTrackIDs: Set(hits.songs.map { index.tracks[$0.position].record.trackID }),
            albumIDs: Set(hits.albums.map { index.albums[$0.position].group.albumID }),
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
        match: RankedMatch<SearchMetadataMatch>,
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
