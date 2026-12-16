//
//  CatalogMetadataSearchCache.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// Search's view of the catalog store (DATA 10): stored songs, albums and
/// artists of one server, found with the engine's folding, so that a server
/// result seen once can be found and opened again without the server.
/// Live answers are kept as stubs, which only fill empty fields.
final nonisolated class CatalogMetadataSearchCache: SearchCatalogCache, @unchecked Sendable {
    /// Most stored candidates per kind. The session ranks them with the
    /// exact tier and drops the ones that only contain the text.
    static let candidateLimit = 50

    private let cache: CatalogMetadataCache
    private let artworkURL: @Sendable (String) -> String?
    private let lock = NSLock()
    private var configuration: Task<Void, Never>?

    /// `artworkURL` turns a cover art ID into the URL a live answer would
    /// carry. The store keeps only the ID.
    init(cache: CatalogMetadataCache, artworkURL: @escaping @Sendable (String) -> String?) {
        self.cache = cache
        self.artworkURL = artworkURL
    }

    convenience init(cache: CatalogMetadataCache, apiClient: APIClient) {
        self.init(cache: cache) { coverArtID in
            apiClient.artworkURL(coverArtID: coverArtID, width: 600, height: 600)?.absoluteString
        }
    }

    func matches(for query: SearchQuery, serverKey: CatalogServerKey) async -> ServerSearchResults {
        await configureIfNeeded()
        let found = await cache.searchCandidates(
            terms: SearchCatalogText.terms(for: query),
            server: serverKey,
            limitPerKind: Self.candidateLimit,
        )
        let artworkURL = artworkURL
        return ServerSearchResults(
            songs: found.songs.map { CatalogRecordMapper.catalogSong($0.record, artworkURL: artworkURL) },
            albums: found.albums.map { CatalogRecordMapper.catalogAlbum($0.record, tracks: [], artworkURL: artworkURL) },
            artists: found.artists.map { CatalogRecordMapper.catalogArtist($0.record, artworkURL: artworkURL) },
        )
    }

    func store(_ results: ServerSearchResults, serverKey: CatalogServerKey, requestedAt: Date) async {
        await configureIfNeeded()
        await CatalogAnswerRecorder.recordStubs(
            songs: results.songs,
            albums: results.albums,
            artists: results.artists,
            server: serverKey,
            requestedAt: requestedAt,
            in: cache,
        )
    }

    /// The store folds its search text once it knows how; rows written
    /// before then (album pages open before the first search) are folded
    /// at that moment. Done on first use, so launch never opens the file.
    private func configureIfNeeded() async {
        let task = lock.withLock {
            if let configuration {
                return configuration
            }
            let cache = cache
            let task = Task {
                await cache.configureSearchText(SearchCatalogText.folding)
            }
            configuration = task
            return task
        }
        await task.value
    }
}
