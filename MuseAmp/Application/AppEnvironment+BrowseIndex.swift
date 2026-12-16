//
//  AppEnvironment+BrowseIndex.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

extension AppEnvironment {
    /// Brings the browse index up to date in the background after launch:
    /// the upgrade backfill, a rebuild after recovery, or nothing. Lists
    /// work meanwhile, without letter sections.
    func startBrowseIndexMaintenance() {
        let databaseManager = databaseManager
        Task.detached(priority: .utility) {
            do {
                try await databaseManager.maintainBrowseIndexIfNeeded()
            } catch {
                AppLog.error("AppEnvironment", "maintainBrowseIndexIfNeeded failed error=\(error.localizedDescription)")
            }
        }
    }

    /// Album and artist covers in the browse index follow the artwork cache:
    /// whoever writes it posts `.artworkDidUpdate`, and the kit re-checks
    /// those tracks off the main thread.
    func observeArtworkCacheForBrowseIndex() -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: .artworkDidUpdate,
            object: nil,
            queue: nil,
        ) { [weak databaseManager] notification in
            let trackIDs = Set(notification.userInfo?[AppNotificationUserInfoKey.trackIDs] as? [String] ?? [])
            guard !trackIDs.isEmpty, let databaseManager else { return }
            DispatchQueue.global(qos: .utility).async {
                databaseManager.artworkCacheDidChange(trackIDs: trackIDs)
            }
        }
    }
}
