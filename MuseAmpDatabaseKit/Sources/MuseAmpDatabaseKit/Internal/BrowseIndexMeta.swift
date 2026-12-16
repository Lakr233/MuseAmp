//
//  BrowseIndexMeta.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Meta keys of the browse index in `index_meta`. Builds before schema
/// version 2 never write them.
enum BrowseIndexMeta {
    enum State: String {
        /// Every derived row is current.
        case ready
        /// Rows with `keys_version` behind need the background pass.
        case pending
        /// An older build wrote to the file: empty the derived tables and
        /// compute everything again.
        case pendingFull = "pending_full"
    }

    static let stateKey = "browse_state"
    static let versionKey = "browse_version"
    /// OS major version that computed the keys; ICU transliteration can
    /// change with it.
    static let platformKey = "keys_platform"
    /// Set when a write changed the set of known whole credits, so
    /// ambiguous credits are parsed again by the background pass.
    static let creditsPendingKey = "credits_reevaluate"
    /// The index was recreated after damage: rebuild it from the audio
    /// files before anything else.
    static let needsRebuildKey = "needs_rebuild"

    static var currentPlatform: String {
        String(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }
}

/// The browse index state the queries and the app read, kept in memory.
final class BrowseIndexStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var value: BrowseIndexState = .building(completed: 0, total: 0)

    var state: BrowseIndexState {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    var isReady: Bool {
        state == .ready
    }

    func set(_ newValue: BrowseIndexState) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}
