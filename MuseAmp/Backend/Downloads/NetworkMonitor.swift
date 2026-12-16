//
//  NetworkMonitor.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import Network

@MainActor
final class NetworkMonitor {
    nonisolated enum ConnectionType: Equatable {
        case wifi
        case cellular
        case none
    }

    /// Starts as `.none` before the first report; read `hasReported` to
    /// tell "no network" from "not known yet".
    let connectionTypePublisher = CurrentValueSubject<ConnectionType, Never>(.none)
    /// Becomes true with the first path report and stays true. A launch in
    /// airplane mode reports `.none`, which leaves `connectionTypePublisher`
    /// unchanged, so this flag is what tells the app it is offline.
    let hasReportedPublisher = CurrentValueSubject<Bool, Never>(false)

    var connectionType: ConnectionType {
        connectionTypePublisher.value
    }

    var hasReported: Bool {
        hasReportedPublisher.value
    }

    var isWiFi: Bool {
        connectionType == .wifi
    }

    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "app.network-monitor")

    /// Tests pass `startsMonitoring: false` and drive `handlePathUpdate`.
    init(startsMonitoring: Bool = true) {
        guard startsMonitoring else {
            return
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let type: ConnectionType = if path.status != .satisfied {
                .none
            } else if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
                .wifi
            } else if path.usesInterfaceType(.cellular) {
                .cellular
            } else {
                .wifi
            }
            Task { @MainActor [weak self] in
                self?.handlePathUpdate(type)
            }
        }
        monitor.start(queue: monitorQueue)
    }

    deinit {
        monitor.cancel()
    }

    /// Publishes a changed connection type first, then the first report, so
    /// a subscriber combining both never sees "reported, no network" on the
    /// way to Wi-Fi.
    func handlePathUpdate(_ type: ConnectionType) {
        if connectionTypePublisher.value != type {
            connectionTypePublisher.send(type)
        }
        if !hasReportedPublisher.value {
            hasReportedPublisher.send(true)
        }
    }
}
