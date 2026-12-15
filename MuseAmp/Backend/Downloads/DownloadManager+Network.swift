//
//  DownloadManager+Network.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import ConfigurableKit
import Digger
import Foundation
import MuseAmpDatabaseKit

// MARK: - Network Observation

extension DownloadManager {
    func observeConcurrencyChanges() {
        ConfigurableKit.publisher(forKey: AppPreferences.maxConcurrentDownloadsKey, type: Int.self)
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self else { return }
                // Digger rebuilds its URLSession when the limit is assigned,
                // cancelling every in-flight download. Our own queue gating
                // picks up the new limit immediately; Digger's session limit is
                // synced later when no download is active.
                AppLog.info(self, "Max concurrent downloads changed to \(maxConcurrent)")
                syncDiggerConcurrencyIfNeeded()
                processNextIfNeeded()
            }
            .store(in: &cancellables)
    }

    func observeNetworkChanges() {
        networkMonitor.connectionTypePublisher
            .removeDuplicates()
            .sink { [weak self] connectionType in
                self?.handleNetworkChange(connectionType)
            }
            .store(in: &cancellables)
    }

    func handleNetworkChange(_ connectionType: NetworkMonitor.ConnectionType) {
        AppLog.info(self, "Network changed to \(connectionType), isPausedAll=\(isPausedAll)")
        switch connectionType {
        case .wifi:
            guard !isPausedAll else { return }
            var resumedCount = 0
            for key in tasks.keys {
                if tasks[key]?.state == .waitingForNetwork {
                    tasks[key]?.state = .waiting
                    persistRecord(trackID: key, state: .queued)
                    resumedCount += 1
                }
            }
            AppLog.info(self, "WiFi available: resumed \(resumedCount) network-waiting tasks")
            publishSnapshot()
            processNextIfNeeded()

        case .cellular:
            deferDownloadingTasks(where: { !cellularAllowedTrackIDs.contains($0) }, reason: "Cellular active")

        case .none:
            deferDownloadingTasks(where: { _ in true }, reason: "No connection")
        }
    }

    private func deferDownloadingTasks(where predicate: (String) -> Bool, reason: String) {
        guard !isPausedAll else { return }
        var deferredCount = 0
        for key in tasks.keys where tasks[key]?.state == .downloading && predicate(key) {
            if let url = tasks[key]?.url {
                DiggerManager.shared.stopTask(for: url)
            }
            tasks[key]?.state = .waitingForNetwork
            tasks[key]?.speed = 0
            persistRecord(trackID: key, state: .waitingForNetwork)
            deferredCount += 1
        }
        updateDeferredStatesForPendingTasks()
        AppLog.info(self, "\(reason): deferred \(deferredCount) downloading tasks")
        publishSnapshot()
    }

    func shouldDeferForNetwork(trackID: String) -> Bool {
        let connection = networkMonitor.connectionType
        if connection == .wifi {
            return false
        }
        if connection == .none {
            return true
        }
        return !cellularAllowedTrackIDs.contains(trackID)
    }
}
