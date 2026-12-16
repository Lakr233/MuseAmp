//
//  DatabaseManager+CatalogCache.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

extension DatabaseManager {
    /// What the catalog cache must keep whatever its age or size: albums and
    /// songs the device can play, the ones playlists name, and queued
    /// downloads. Nil before the library is open, which makes eviction skip
    /// age and size limits for that pass.
    func catalogProtectedIDs() -> CatalogProtectedIDs? {
        guard indexStore != nil, stateStore != nil else {
            return nil
        }
        do {
            // WCDB shares one core per path, so these use the stores' handles.
            let index = WCDBSwift.Database(at: paths.indexDatabaseURL.path)
            let state = WCDBSwift.Database(at: paths.stateDatabaseURL.path)
            var protected = CatalogProtectedIDs()
            func collect(_ rows: MultiRowsValue) {
                for row in rows where row.count == 2 {
                    let songID = row[0].stringValue
                    let albumID = row[1].stringValue
                    if !songID.isEmpty {
                        protected.songIDs.insert(songID)
                    }
                    if !albumID.isEmpty {
                        protected.albumIDs.insert(albumID)
                    }
                }
            }
            try collect(index.getRows(
                on: [TrackRow.Properties.trackID, TrackRow.Properties.albumID],
                fromTable: TrackRow.tableName,
            ))
            try collect(state.getRows(
                on: [PlaylistEntryRow.Properties.trackID, PlaylistEntryRow.Properties.albumID],
                fromTable: PlaylistEntryRow.tableName,
            ))
            try collect(state.getRows(
                on: [DownloadJobRow.Properties.trackID, DownloadJobRow.Properties.albumID],
                fromTable: DownloadJobRow.tableName,
            ))
            return protected
        } catch {
            logger.error("DatabaseManager", "catalog protected IDs failed error=\(error.localizedDescription)")
            return nil
        }
    }

    static func makeCatalogCache(paths: LibraryPaths, logSink: LogSink?, link: CatalogProtectionLink) -> CatalogMetadataCache {
        CatalogMetadataCache(databaseURL: paths.catalogCacheDatabaseURL, logSink: logSink) {
            link.manager?.catalogProtectedIDs()
        }
    }
}

/// Lets the cache reach its manager without a retain cycle; the manager
/// sets itself once its initializer finishes.
final class CatalogProtectionLink: @unchecked Sendable {
    private let lock = NSLock()
    private weak var storage: DatabaseManager?

    var manager: DatabaseManager? {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}
