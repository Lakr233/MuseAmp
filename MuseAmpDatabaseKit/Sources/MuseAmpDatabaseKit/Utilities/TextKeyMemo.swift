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
///
/// Both keys are pure functions of the text, so a miss also asks a bounded
/// cache shared by the process: a single ingest then does not transform the
/// album and artist names the previous write already did.
struct TextKeyMemo {
    private var identityKeys: [String: String] = [:]
    private var indexKeys: [TextIndexEntry: LibraryIndexKey] = [:]

    /// ``ArtistIdentity/key(for:)``, computed once per distinct name.
    mutating func identityKey(for name: String) -> String {
        if let cached = identityKeys[name] {
            return cached
        }
        let key = SharedTextKeys.shared.identityKey(for: name)
        identityKeys[name] = key
        return key
    }

    /// ``LibraryIndexKey/make(_:kind:)``, computed once per distinct text
    /// and kind.
    mutating func indexKey(_ text: String, kind: LibraryIndexKey.Kind) -> LibraryIndexKey {
        let entry = TextIndexEntry(text: text, kind: kind)
        if let cached = indexKeys[entry] {
            return cached
        }
        let key = SharedTextKeys.shared.indexKey(entry)
        indexKeys[entry] = key
        return key
    }
}

struct TextIndexEntry: Hashable {
    let text: String
    let kind: LibraryIndexKey.Kind
}

/// Keys computed by any memo in the process. Emptied when it reaches
/// `limit` entries, so a library with more distinct names than that only
/// loses the reuse, never memory.
final class SharedTextKeys: @unchecked Sendable {
    static let shared = SharedTextKeys()

    let limit: Int
    private let lock = NSLock()
    private var identityKeys: [String: String] = [:]
    private var indexKeys: [TextIndexEntry: LibraryIndexKey] = [:]

    init(limit: Int = 8192) {
        self.limit = limit
    }

    func identityKey(for name: String) -> String {
        lock.lock()
        let cached = identityKeys[name]
        lock.unlock()
        if let cached {
            return cached
        }
        let key = ArtistIdentity.key(for: name)
        lock.lock()
        if identityKeys.count >= limit {
            identityKeys.removeAll(keepingCapacity: true)
        }
        identityKeys[name] = key
        lock.unlock()
        return key
    }

    func indexKey(_ entry: TextIndexEntry) -> LibraryIndexKey {
        lock.lock()
        let cached = indexKeys[entry]
        lock.unlock()
        if let cached {
            return cached
        }
        let key = LibraryIndexKey.make(entry.text, kind: entry.kind)
        lock.lock()
        if indexKeys.count >= limit {
            indexKeys.removeAll(keepingCapacity: true)
        }
        indexKeys[entry] = key
        lock.unlock()
        return key
    }

    /// Entries held now, for tests.
    var count: (identity: Int, index: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (identityKeys.count, indexKeys.count)
    }
}
