//
//  ServerCoverCacheKeyTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import Testing

@MainActor
struct ServerCoverCacheKeyTests {
    @Test
    func `a server cover keeps its cache key across launches, and the key holds no credentials`() throws {
        // Each launch signs cover URLs with a new salt and token.
        let server = CatalogStubServer()
        let first = try #require(server.makeClient(username: "alice", password: "hunter2").artworkURL(coverArtID: "al-1_cover", width: 600, height: 600))
        let second = try #require(server.makeClient(username: "alice", password: "hunter2").artworkURL(coverArtID: "al-1_cover", width: 600, height: 600))
        #expect(first != second)

        let key = ArtworkImageSource.cacheKey(for: second)
        #expect(ArtworkImageSource.cacheKey(for: first) == key)
        let query = try #require(URLComponents(url: second, resolvingAgainstBaseURL: false)?.queryItems)
        let secrets = ["alice", "hunter2", server.host] + query.filter { ["t", "s"].contains($0.name) }.compactMap(\.value)
        for secret in secrets {
            #expect(!key.contains(secret))
        }
    }
}
