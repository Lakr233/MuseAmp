//
//  AppEnvironment+CatalogCache.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

extension AppEnvironment {
    /// Signs out: removes the saved server profile and the catalog metadata
    /// stored for its account. Other accounts' metadata stays.
    func clearServerProfileAndCatalogMetadata() {
        // Read before clearing: the key names the account being removed.
        let catalogServer = apiClient.catalogServerKey
        AppPreferences.clearSubsonicConfiguration()
        guard let catalogServer else {
            return
        }
        let catalogCache = databaseManager.catalogCache
        let libraryResolver = libraryResolver
        Task {
            await libraryResolver.forget(server: catalogServer)
            await catalogCache.removeAll(server: catalogServer)
        }
    }
}
