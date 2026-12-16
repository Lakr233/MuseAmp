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
}
