//
//  SearchResultComposer.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// Everything one screen of results is made from.
nonisolated struct SearchComposition: Sendable {
    var query: SearchQuery
    var scope: SearchScope
    var local: LocalSearchResults
    /// Server rows already reconciled with the library, and the local
    /// items they duplicated.
    var server: ServerReconciliation
    /// Server kinds that may have more rows than listed.
    var serverHasMore: Set<ServerSearchKind>
    var expandedLyrics: Set<String>

    init(
        query: SearchQuery,
        scope: SearchScope,
        local: LocalSearchResults,
        server: ServerReconciliation = ServerReconciliation(results: ServerSearchResults()),
        serverHasMore: Set<ServerSearchKind> = [],
        expandedLyrics: Set<String> = [],
    ) {
        self.query = query
        self.scope = scope
        self.local = local
        self.server = server
        self.serverHasMore = serverHasMore
        self.expandedLyrics = expandedLyrics
    }
}

/// Turns local and server results into the sections on screen
/// (SEARCH_DESIGN 1.5, 1.6, 2.2). Pure, so that any change of input gives
/// the same screen.
nonisolated enum SearchResultComposer {
    /// Passages listed under a song in the Lyrics scope before "More".
    static let collapsedPassageCount = 2

    static func sections(for composition: SearchComposition) -> [SearchResultSection] {
        let scope = composition.scope
        var sections = composition.local.sections.filter { $0.kind.isShown(in: scope) }
        sections = sections.map { section in
            section.kind == .lyrics ? expandingLyrics(section, scope: scope, expanded: composition.expandedLyrics) : section
        }
        promote(composition, into: &sections)
        sections += serverSections(composition)
        return withUniqueRows(placingExactTitlesBeforeLyrics(sections, query: composition.query))
    }

    /// A song or album titled exactly as the query ranks above songs found
    /// only by their lyrics: a section after Lyrics that shows one, a server
    /// section usually, moves up to just before Lyrics. The other sections
    /// keep their order.
    static func placingExactTitlesBeforeLyrics(_ sections: [SearchResultSection], query: SearchQuery) -> [SearchResultSection] {
        guard let lyricsIndex = sections.firstIndex(where: { $0.kind == .lyrics }) else {
            return sections
        }
        let later = sections[(lyricsIndex + 1)...]
        let moving = later.filter { section in
            section.rows.contains { $0.hasExactTitle(for: query) }
        }
        guard !moving.isEmpty else {
            return sections
        }
        let movingKinds = Set(moving.map(\.kind))
        return Array(sections[..<lyricsIndex]) + moving + [sections[lyricsIndex]]
            + later.filter { !movingKinds.contains($0.kind) }
    }

    // MARK: Local

    /// Local results searched in another scope, cut to the sections and
    /// caps of `scope`. A section cut short offers Show All in All.
    static func adapting(_ local: LocalSearchResults, to scope: SearchScope) -> LocalSearchResults {
        let sections = local.sections.compactMap { section -> SearchResultSection? in
            guard section.kind.isShown(in: scope) else {
                return nil
            }
            let limit = scope == .all ? section.kind.rowsInAll : section.kind.rowsInScope
            let rows = Array(section.rows.prefix(limit))
            let canShowAll = scope == .all && (section.canShowAll || section.rows.count > rows.count)
            return SearchResultSection(kind: section.kind, rows: rows, canShowAll: canShowAll)
        }
        return LocalSearchResults(
            sections: sections,
            indexState: local.indexState,
            isFuzzy: local.isFuzzy,
            songTrackIDs: local.songTrackIDs,
            albumIDs: local.albumIDs,
        )
    }

    /// In the Lyrics scope each song is followed by its other passages, two
    /// at first, and a "More" row for the rest.
    static func expandingLyrics(_ section: SearchResultSection, scope: SearchScope, expanded: Set<String>) -> SearchResultSection {
        guard scope == .lyrics else {
            return section
        }
        var rows: [SearchRow] = []
        for row in section.rows {
            rows.append(row)
            guard case let .lyrics(hit) = row, !hit.others.isEmpty else {
                continue
            }
            let isExpanded = expanded.contains(hit.track.trackID)
            let shown = isExpanded ? hit.others : Array(hit.others.prefix(collapsedPassageCount))
            rows += shown.map { .lyricsPassage(track: hit.track, passage: $0) }
            if shown.count < hit.others.count {
                rows.append(.moreLyrics(trackID: hit.track.trackID, count: hit.others.count - shown.count))
            }
        }
        return SearchResultSection(kind: section.kind, rows: rows, canShowAll: section.canShowAll)
    }

    /// Local items that a dropped server row duplicated but that did not
    /// match themselves join their local section (critique 8), after the
    /// matched rows and within the section's cap.
    static func promote(_ composition: SearchComposition, into sections: inout [SearchResultSection]) {
        let query = composition.query
        let scope = composition.scope
        let tracks = composition.server.localTracks.filter { !composition.local.songTrackIDs.contains($0.trackID) }
        if SearchSectionKind.songs.isShown(in: scope), !tracks.isEmpty {
            let rows = tracks.map { SearchRow.song(LibrarySearchEngine.songHit($0, query: query, isFuzzy: false)) }
            append(rows, to: .songs, in: &sections, scope: scope)
        }
        let albums = composition.server.localAlbums.filter { !composition.local.albumIDs.contains($0.albumID) }
        if SearchSectionKind.albums.isShown(in: scope), !albums.isEmpty {
            let rows = albums.map { SearchRow.album(LibrarySearchEngine.albumHit($0, query: query, isFuzzy: false)) }
            append(rows, to: .albums, in: &sections, scope: scope)
        }
    }

    static func append(_ rows: [SearchRow], to kind: SearchSectionKind, in sections: inout [SearchResultSection], scope: SearchScope) {
        let limit = scope == .all ? kind.rowsInAll : kind.rowsInScope
        if let index = sections.firstIndex(where: { $0.kind == kind }) {
            let existing = sections[index]
            let room = max(0, limit - existing.rows.count)
            sections[index] = SearchResultSection(
                kind: kind,
                rows: existing.rows + rows.prefix(room),
                canShowAll: existing.canShowAll || (scope == .all && rows.count > room),
            )
        } else {
            // After the matched sections: these rows matched nothing.
            let insertAt = sections.firstIndex(where: \.kind.isServer) ?? sections.endIndex
            sections.insert(
                SearchResultSection(kind: kind, rows: Array(rows.prefix(limit)), canShowAll: scope == .all && rows.count > limit),
                at: insertAt,
            )
        }
    }

    // MARK: Server

    /// Server sections follow the local ones in a fixed order, so a late
    /// answer leaves the local rows in place; only a section with an exact
    /// title goes before Lyrics (``placingExactTitlesBeforeLyrics(_:query:)``).
    static func serverSections(_ composition: SearchComposition) -> [SearchResultSection] {
        let query = composition.query
        let results = composition.server.results
        var sections: [SearchResultSection] = []

        func add(_ kind: SearchSectionKind, _ rows: [SearchRow]) {
            guard kind.isShown(in: composition.scope), !rows.isEmpty, let serverKind = ServerSearchKind(kind) else {
                return
            }
            let mayHaveMore = composition.serverHasMore.contains(serverKind)
            if composition.scope == .all {
                let shown = Array(rows.prefix(kind.rowsInAll))
                sections.append(SearchResultSection(kind: kind, rows: shown, canShowAll: rows.count > shown.count || mayHaveMore))
            } else {
                sections.append(SearchResultSection(kind: kind, rows: rows, canShowAll: false))
            }
        }

        add(.serverSongs, results.songs.map { song in
            .serverSong(ServerSongHit(
                song: song,
                title: SearchMatcher.highlight(song.attributes.name.sanitizedTrackTitle, query: query),
                artist: SearchMatcher.highlight(song.attributes.artistName, query: query),
                album: SearchMatcher.highlight(song.attributes.albumName ?? "", query: query),
            ))
        })
        add(.serverAlbums, results.albums.map { album in
            .serverAlbum(ServerAlbumHit(
                album: album,
                title: SearchMatcher.highlight(album.attributes.name, query: query),
                artist: SearchMatcher.highlight(album.attributes.artistName, query: query),
            ))
        })
        add(.serverArtists, results.artists.map { artist in
            .serverArtist(ServerArtistHit(
                artist: ArtistReference(name: artist.attributes.name, serverID: artist.id),
                name: SearchMatcher.highlight(artist.attributes.name, query: query),
                artwork: artist.attributes.artwork,
                albumCount: artist.attributes.albumCount,
            ))
        })
        return sections
    }

    /// A diffable snapshot traps on a repeated item, so a row whose ID was
    /// already listed is left out, and a section left without rows goes.
    static func withUniqueRows(_ sections: [SearchResultSection]) -> [SearchResultSection] {
        var seen: Set<SearchRowID> = []
        return sections.compactMap { section in
            let rows = section.rows.filter { seen.insert($0.id).inserted }
            guard !rows.isEmpty else {
                return nil
            }
            return rows.count == section.rows.count
                ? section
                : SearchResultSection(kind: section.kind, rows: rows, canShowAll: section.canShowAll)
        }
    }
}
