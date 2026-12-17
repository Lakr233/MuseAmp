//
//  SpotlightIndexedState.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import CryptoKit
import Foundation

/// What Spotlight was last given, kept between launches: for each kind, a
/// fingerprint of every indexed entity by its ID. A launch then sends only
/// what changed while the app was closed instead of deleting and indexing
/// the whole library again, which background launches (Siri, Shortcuts,
/// CarPlay) would otherwise do each time.
nonisolated struct SpotlightIndexedState: Codable, Equatable, Sendable {
    /// Raise it when the indexed fields or the fingerprint change, so the
    /// next launch indexes everything once.
    static let currentVersion = 1

    var version = Self.currentVersion
    /// The app language the subtitles were indexed in ("1 song", "1 首歌曲").
    var language: String
    /// Fingerprint by ID; nil when that kind was never indexed (albums and
    /// artists wait for the browse index).
    var playlists: [String: String]?
    var albums: [String: String]?
    var artists: [String: String]?

    init(language: String) {
        self.language = language
    }
}

/// Where the state is kept between launches.
nonisolated protocol SpotlightIndexedStateStore: Sendable {
    /// Nil when nothing is saved or it cannot be read.
    func load() async -> SpotlightIndexedState?
    func save(_ state: SpotlightIndexedState) async throws
}

/// A JSON file in Caches: never restored from a backup onto a device whose
/// Spotlight index is empty, and if the system purges it, the next launch
/// indexes everything once.
nonisolated struct SpotlightIndexedStateFile: SpotlightIndexedStateStore {
    let url: URL

    static var defaultURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("spotlight-indexed-entities.json", isDirectory: false)
    }

    func load() async -> SpotlightIndexedState? {
        let url = url
        return await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url) else {
                return nil
            }
            return try? JSONDecoder().decode(SpotlightIndexedState.self, from: data)
        }.value
    }

    func save(_ state: SpotlightIndexedState) async throws {
        let url = url
        try await Task.detached(priority: .utility) {
            let data = try JSONEncoder().encode(state)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }.value
    }
}

/// An entity Spotlight lists, as the saved state knows it.
@available(iOS 17.0, *)
nonisolated protocol SpotlightIndexable: Identifiable, Equatable, Sendable where ID: Sendable {
    /// The ID as saved.
    var spotlightKey: String { get }
    /// The ID back from `spotlightKey`; nil when it does not parse.
    static func spotlightID(fromKey key: String) -> ID?
    /// What Spotlight shows of it; a change re-indexes it.
    var spotlightFields: [String] { get }
}

@available(iOS 17.0, *)
nonisolated extension SpotlightIndexable {
    var spotlightFingerprint: String {
        SpotlightFingerprint.of(spotlightFields)
    }
}

@available(iOS 17.0, *)
nonisolated extension SpotlightIndexable where ID == String {
    var spotlightKey: String {
        id
    }

    static func spotlightID(fromKey key: String) -> String? {
        key
    }
}

@available(iOS 17.0, *)
nonisolated extension PlaylistEntity: SpotlightIndexable {
    var spotlightKey: String {
        id.uuidString
    }

    static func spotlightID(fromKey key: String) -> UUID? {
        UUID(uuidString: key)
    }

    var spotlightFields: [String] {
        [name, String(songCount)]
    }
}

@available(iOS 17.0, *)
nonisolated extension AlbumEntity: SpotlightIndexable {
    var spotlightFields: [String] {
        [title, artistName]
    }
}

@available(iOS 17.0, *)
nonisolated extension ArtistEntity: SpotlightIndexable {
    var spotlightFields: [String] {
        [name, String(songCount)]
    }
}

nonisolated enum SpotlightFingerprint {
    /// A digest that stays the same across launches (`Hasher` is seeded
    /// per process). Each field is length-prefixed, so ["ab", "c"] and
    /// ["a", "bc"] differ.
    static func of(_ fields: [String]) -> String {
        var hash = SHA256()
        for field in fields {
            let bytes = Data(field.utf8)
            withUnsafeBytes(of: UInt64(bytes.count).littleEndian) { hash.update(bufferPointer: $0) }
            hash.update(data: bytes)
        }
        return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
