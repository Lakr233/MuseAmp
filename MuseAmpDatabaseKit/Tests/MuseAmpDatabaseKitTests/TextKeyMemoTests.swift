//
//  TextKeyMemoTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing

struct TextKeyMemoTests {
    @Test
    func `memoized keys equal freshly computed keys`() {
        var memo = TextKeyMemo()
        let names = ["周杰倫", "周杰伦", "The Beatles", "Unknown Artist", "曾轶可", "曾轶可"]
        for _ in 0 ..< 2 {
            for name in names {
                #expect(memo.identityKey(for: name) == ArtistIdentity.key(for: name))
                for kind in [LibraryIndexKey.Kind.title, .artist, .album] {
                    #expect(memo.indexKey(name, kind: kind) == LibraryIndexKey.make(name, kind: kind))
                }
            }
        }
        #expect(memo.indexKey("曾轶可", kind: .artist).letter == "Z")
        #expect(memo.indexKey("曾轶可", kind: .title).letter == "C")
    }

    @Test
    func `the shared cache matches a direct computation and stays bounded`() {
        let cache = SharedTextKeys(limit: 3)
        let names = ["周杰伦", "The Beatles", "Ólafur Arnalds", "曾轶可", "Various Artists"]
        for _ in 0 ..< 2 {
            for name in names {
                #expect(cache.identityKey(for: name) == ArtistIdentity.key(for: name))
                for kind in [LibraryIndexKey.Kind.title, .artist, .album] {
                    #expect(cache.indexKey(TextIndexEntry(text: name, kind: kind)) == LibraryIndexKey.make(name, kind: kind))
                }
            }
        }
        #expect(cache.count.identity <= 3)
        #expect(cache.count.index <= 3)
    }

    @Test
    func `the platform stamp is computed and stable`() {
        let stamp = BrowseIndexMeta.currentPlatform
        #expect(!stamp.isEmpty)
        #expect(stamp == BrowseIndexMeta.currentPlatform)
        #expect(stamp.hasPrefix("darwin") || stamp.hasPrefix("os"))
    }
}
