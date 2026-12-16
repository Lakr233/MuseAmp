//
//  SearchCatalogCache.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// Stored server metadata, so that server results can be found and opened
/// when the server cannot be reached (SEARCH_DESIGN 4.1, critique 7).
/// `serverKey` identifies one server and account.
nonisolated protocol SearchCatalogCache: Sendable {
    /// Stored songs, albums and artists matching `query`, best first.
    func matches(for query: SearchQuery, serverKey: CatalogServerKey) async -> ServerSearchResults
    /// Keeps a live answer. `requestedAt` is when its request started, so
    /// an answer that started before a sign-out is not stored again.
    func store(_ results: ServerSearchResults, serverKey: CatalogServerKey, requestedAt: Date) async
}

/// Finds and stores nothing.
nonisolated struct EmptySearchCatalogCache: SearchCatalogCache {
    func matches(for _: SearchQuery, serverKey _: CatalogServerKey) async -> ServerSearchResults {
        ServerSearchResults()
    }

    func store(_: ServerSearchResults, serverKey _: CatalogServerKey, requestedAt _: Date) async {}
}

/// The folding the catalog store must use for its search text, so that its
/// candidates agree with the engine (Simplified and Traditional Chinese,
/// width, case and accents fold alike).
nonisolated enum SearchCatalogText {
    /// Bump when `SearchTextFolder` changes its output; the store then
    /// folds every row again.
    /// 2: Simplified forms outside the BMP fold to their Traditional
    /// character.
    /// 3: 噁 and its form outside the BMP fold to 恶.
    static let version = 3

    /// Pass to `CatalogMetadataCache.configureSearchText` once at launch.
    static let folding = CatalogSearchTextFolding(version: version) { text in
        String(decoding: SearchTextFolder.fold(text), as: UTF16.self)
    }

    /// Terms for `CatalogMetadataCache.searchCandidates`: each query term,
    /// folded the same way.
    static func terms(for query: SearchQuery) -> [String] {
        query.terms.map { String(decoding: $0.units, as: UTF16.self) }
    }
}
