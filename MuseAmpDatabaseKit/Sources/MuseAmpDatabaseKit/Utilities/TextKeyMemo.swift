//
//  TextKeyMemo.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Remembers keys for the length of one write batch. A rebuild or backfill
/// of 10k tracks sees about 1,500 distinct artist strings, so most artist
/// and album keys repeat. Create one per batch and drop it afterwards; it is
/// not shared between threads.
struct TextKeyMemo {
    private struct IndexEntry: Hashable {
        let text: String
        let kind: LibraryIndexKey.Kind
    }

    private var identityKeys: [String: String] = [:]
    private var indexKeys: [IndexEntry: LibraryIndexKey] = [:]

    /// ``ArtistIdentity/key(for:)``, computed once per distinct name.
    mutating func identityKey(for name: String) -> String {
        if let cached = identityKeys[name] {
            return cached
        }
        let key = ArtistIdentity.key(for: name)
        identityKeys[name] = key
        return key
    }

    /// ``LibraryIndexKey/make(_:kind:)``, computed once per distinct text
    /// and kind.
    mutating func indexKey(_ text: String, kind: LibraryIndexKey.Kind) -> LibraryIndexKey {
        let entry = IndexEntry(text: text, kind: kind)
        if let cached = indexKeys[entry] {
            return cached
        }
        let key = LibraryIndexKey.make(text, kind: kind)
        indexKeys[entry] = key
        return key
    }
}
