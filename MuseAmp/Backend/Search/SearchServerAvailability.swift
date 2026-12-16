//
//  SearchServerAvailability.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation

nonisolated enum SearchNetworkState: Hashable, Sendable {
    /// Not reported yet: requests are tried.
    case unknown
    case offline
    case online
}

/// What search needs to know about the network. `ServerAvailabilityMonitor`
/// (DATA 11.2) replaces ``NetworkMonitorSearchAvailability`` once it exists,
/// so that search and the album page agree on offline versus unreachable.
@MainActor
protocol SearchServerAvailability: AnyObject {
    var networkState: SearchNetworkState { get }
    /// Current value first, then each change.
    var networkStatePublisher: AnyPublisher<SearchNetworkState, Never> { get }
    /// Every server search request reports how it ended.
    func serverRequestFinished(succeeded: Bool)
}

extension SearchServerAvailability {
    func serverRequestFinished(succeeded _: Bool) {}
}

/// Reads `NetworkMonitor`. Its subject starts as `.none` before the first
/// path update and repeats no value, so a launch without a connection never
/// publishes. `.none` therefore counts as offline only after a connection
/// was seen; until then the state is unknown and requests are tried.
@MainActor
final class NetworkMonitorSearchAvailability: SearchServerAvailability {
    private let subject = CurrentValueSubject<SearchNetworkState, Never>(.unknown)
    private var cancellables = Set<AnyCancellable>()
    private var hasSeenConnection = false

    init(networkMonitor: NetworkMonitor) {
        networkMonitor.connectionTypePublisher
            .sink { [weak self] type in
                self?.receive(type)
            }
            .store(in: &cancellables)
    }

    var networkState: SearchNetworkState {
        subject.value
    }

    var networkStatePublisher: AnyPublisher<SearchNetworkState, Never> {
        subject.removeDuplicates().eraseToAnyPublisher()
    }

    private func receive(_ type: NetworkMonitor.ConnectionType) {
        switch type {
        case .wifi, .cellular:
            hasSeenConnection = true
            subject.send(.online)
        case .none:
            subject.send(hasSeenConnection ? .offline : .unknown)
        }
    }
}
