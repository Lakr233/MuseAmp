//
//  ServerSearchService.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import SubsonicClientKit

/// The one server call search makes. `APIClient` is the real one.
nonisolated protocol SearchCatalogClient: Sendable {
    func searchCatalog(
        query: String,
        songs: SearchPageRequest,
        albums: SearchPageRequest,
        artists: SearchPageRequest,
    ) async throws -> ServerSearchResults
}

extension APIClient: SearchCatalogClient {
    nonisolated func searchCatalog(
        query: String,
        songs: SearchPageRequest,
        albums: SearchPageRequest,
        artists: SearchPageRequest,
    ) async throws -> ServerSearchResults {
        let results = try await searchCatalog(
            query: query,
            songs: SearchPageWindow(count: songs.limit, offset: songs.offset),
            albums: SearchPageWindow(count: albums.limit, offset: albums.offset),
            artists: SearchPageWindow(count: artists.limit, offset: artists.offset),
        )
        return ServerSearchResults(
            songs: results.songs?.data ?? [],
            albums: results.albums?.data ?? [],
            artists: results.artists?.data ?? [],
        )
    }
}

nonisolated enum ServerSearchKind: CaseIterable, Hashable, Sendable {
    case songs, albums, artists

    var sectionKind: SearchSectionKind {
        switch self {
        case .songs: .serverSongs
        case .albums: .serverAlbums
        case .artists: .serverArtists
        }
    }

    init?(_ kind: SearchSectionKind) {
        switch kind {
        case .serverSongs: self = .songs
        case .serverAlbums: self = .albums
        case .serverArtists: self = .artists
        default: return nil
        }
    }
}

/// Server results for one query so far, merged over its script forms, with
/// where each form stopped for each kind.
nonisolated struct ServerSearchPage: Sendable, Equatable {
    nonisolated struct Cursor: Sendable, Equatable {
        var offset = 0
        var isExhausted = false
    }

    let query: SearchQuery
    /// The forms sent, the query as typed first.
    let forms: [String]
    var results = ServerSearchResults()
    /// Per form, per kind. A form that failed has no entry for the kind and
    /// is tried again on the next page.
    var cursors: [[ServerSearchKind: Cursor]]

    init(query: SearchQuery, forms: [String]) {
        self.query = query
        self.forms = forms
        cursors = Array(repeating: [:], count: forms.count)
    }

    /// The server may have more of `kind`.
    func hasMore(_ kind: ServerSearchKind) -> Bool {
        cursors.contains { $0[kind]?.isExhausted != true }
    }

    /// Adds one form's answer: new IDs only, after what is there.
    mutating func merge(_ answer: ServerSearchResults, form: Int, kinds: Set<ServerSearchKind>, pageSize: Int) {
        guard cursors.indices.contains(form) else {
            return
        }
        for kind in kinds {
            var cursor = cursors[form][kind] ?? Cursor()
            let received = switch kind {
            case .songs: answer.songs.count
            case .albums: answer.albums.count
            case .artists: answer.artists.count
            }
            cursor.offset += received
            cursor.isExhausted = received < pageSize
            cursors[form][kind] = cursor
        }
        if kinds.contains(.songs) {
            results.songs = Self.appendingNew(answer.songs, to: results.songs, id: \.id)
        }
        if kinds.contains(.albums) {
            results.albums = Self.appendingNew(answer.albums, to: results.albums, id: \.id)
        }
        if kinds.contains(.artists) {
            results.artists = Self.appendingNew(answer.artists, to: results.artists, id: \.id)
        }
    }

    static func appendingNew<Item>(_ items: [Item], to existing: [Item], id: (Item) -> String) -> [Item] {
        var seen = Set(existing.map(id))
        return existing + items.filter { seen.insert(id($0)).inserted }
    }

    /// What this page holds that `older` did not.
    func added(since older: ServerSearchPage) -> ServerSearchResults {
        let songs = Set(older.results.songs.map(\.id))
        let albums = Set(older.results.albums.map(\.id))
        let artists = Set(older.results.artists.map(\.id))
        return ServerSearchResults(
            songs: results.songs.filter { !songs.contains($0.id) },
            albums: results.albums.filter { !albums.contains($0.id) },
            artists: results.artists.filter { !artists.contains($0.id) },
        )
    }
}

/// Server search (SEARCH_DESIGN 4.6): one `search3` request per script form,
/// songs, albums and artists together, merged by ID with the typed form
/// first. One form failing is not an error while another answers.
nonisolated struct ServerSearchService: Sendable {
    static let pageSize = 25
    static let maximumForms = 3

    let client: any SearchCatalogClient
    /// Kinds asked for; the others are left out of every request.
    let kinds: Set<ServerSearchKind>

    init(client: any SearchCatalogClient, kinds: Set<ServerSearchKind> = Set(ServerSearchKind.allCases)) {
        self.client = client
        self.kinds = kinds
    }

    /// The query as typed, then its Simplified and Traditional Chinese
    /// versions when they differ. Servers do not fold scripts.
    ///
    /// `ChineseScriptSearchNormalizer.searchForms` is not used: it drops
    /// forms that fold to the same Simplified key, which is every form.
    static func forms(for query: SearchQuery) -> [String] {
        var forms: [String] = []
        for form in [
            query.text,
            ChineseScriptSearchNormalizer.convert(query.text, to: .simplified),
            ChineseScriptSearchNormalizer.convert(query.text, to: .traditional),
        ] where !form.isEmpty && !forms.contains(form) {
            forms.append(form)
        }
        return Array(forms.prefix(maximumForms))
    }

    /// The first page of every kind. Throws when every form failed, with
    /// the typed form's error.
    func firstPage(for query: SearchQuery) async throws -> ServerSearchPage {
        let forms = Self.forms(for: query)
        var page = ServerSearchPage(query: query, forms: forms)
        try await request(&page, forms: Array(forms.indices), kinds: kinds)
        return page
    }

    /// The next page of `kind` from every form that may have more. The page
    /// is returned unchanged when none has.
    func nextPage(after page: ServerSearchPage, kind: ServerSearchKind) async throws -> ServerSearchPage {
        let open = page.cursors.indices.filter { page.cursors[$0][kind]?.isExhausted != true }
        guard kinds.contains(kind), !open.isEmpty else {
            return page
        }
        var next = page
        try await request(&next, forms: open, kinds: [kind])
        return next
    }

    private func request(_ page: inout ServerSearchPage, forms: [Int], kinds: Set<ServerSearchKind>) async throws {
        let snapshot = page
        let answers = await withTaskGroup(of: (Int, Result<ServerSearchResults, any Error>).self) { group in
            for form in forms {
                group.addTask {
                    func window(_ kind: ServerSearchKind) -> SearchPageRequest {
                        guard kinds.contains(kind) else {
                            return .none
                        }
                        return SearchPageRequest(limit: Self.pageSize, offset: snapshot.cursors[form][kind]?.offset ?? 0)
                    }
                    do {
                        let answer = try await client.searchCatalog(
                            query: snapshot.forms[form],
                            songs: window(.songs),
                            albums: window(.albums),
                            artists: window(.artists),
                        )
                        return (form, .success(answer))
                    } catch {
                        return (form, .failure(error))
                    }
                }
            }
            var answers: [Int: Result<ServerSearchResults, any Error>] = [:]
            for await (form, answer) in group {
                answers[form] = answer
            }
            return answers
        }
        try Task.checkCancellation()

        var firstError: (any Error)?
        var succeeded = false
        for form in forms {
            switch answers[form] {
            case let .success(answer):
                page.merge(answer, form: form, kinds: kinds, pageSize: Self.pageSize)
                succeeded = true
            case let .failure(error):
                firstError = firstError ?? error
            case nil:
                continue
            }
        }
        if !succeeded, let firstError {
            throw firstError
        }
    }
}

// MARK: - Stored results

extension ServerSearchService {
    /// Ranks stored server metadata by the local rules (exact tier) and
    /// drops what does not match: the store finds candidates by substring
    /// and knows nothing of word starts or short terms.
    static func rankStored(_ results: ServerSearchResults, query: SearchQuery) -> ServerSearchResults {
        func ranked<Item>(_ items: [Item], fields: (Item) -> [SearchFieldText], title: (Item) -> String, id: (Item) -> String) -> [Item] {
            items
                .compactMap { item in
                    SearchMatcher.matchMetadata(fields(item), query: query, tier: .exact).map { (item, $0) }
                }
                .sorted { lhs, rhs in
                    LibrarySearchEngine.isOrderedBefore(lhs.1, title(lhs.0), id(lhs.0), rhs.1, title(rhs.0), id(rhs.0))
                }
                .map(\.0)
        }
        return ServerSearchResults(
            songs: ranked(results.songs, fields: songFields, title: \.attributes.name, id: \.id),
            albums: ranked(results.albums, fields: albumFields, title: \.attributes.name, id: \.id),
            artists: ranked(results.artists, fields: artistFields, title: \.attributes.name, id: \.id),
        )
    }

    static func songFields(_ song: CatalogSong) -> [SearchFieldText] {
        [
            SearchFieldText(role: .name, text: song.attributes.name),
            SearchFieldText(role: .artist, text: song.attributes.artistName),
            SearchFieldText(role: .album, text: song.attributes.albumName ?? ""),
        ]
    }

    static func albumFields(_ album: CatalogAlbum) -> [SearchFieldText] {
        [
            SearchFieldText(role: .name, text: album.attributes.name),
            SearchFieldText(role: .artist, text: album.attributes.artistName),
        ]
    }

    static func artistFields(_ artist: CatalogArtist) -> [SearchFieldText] {
        [SearchFieldText(role: .name, text: artist.attributes.name)]
    }
}
