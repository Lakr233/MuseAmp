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
    /// A network path, but the last request got no answer. Requests are
    /// still tried; the session retries by itself once this turns online.
    case unreachable
    case online
}

/// What search needs to know about the network and the server. The app
/// passes `ServerAvailabilityMonitor`, so that search and the album page
/// agree on offline versus unreachable (critique 7); tests pass a fake.
@MainActor
protocol SearchServerAvailability: AnyObject {
    var networkState: SearchNetworkState { get }
    /// Current value first, then each change.
    var networkStatePublisher: AnyPublisher<SearchNetworkState, Never> { get }
    /// A server search request got an answer.
    func serverRequestSucceeded()
    /// A server search request failed with `error`.
    func serverRequestFailed(_ error: any Error)
}

extension ServerAvailabilityMonitor: SearchServerAvailability {
    var networkState: SearchNetworkState {
        SearchNetworkState(availability)
    }

    var networkStatePublisher: AnyPublisher<SearchNetworkState, Never> {
        availabilityPublisher
            .map(SearchNetworkState.init)
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// Search answers count as answers for every page: an album page
    /// waiting to retry tries again at once.
    func serverRequestSucceeded() {
        reportAnswer()
    }

    /// Only a request that got no answer makes the server unreachable;
    /// error 70 is an answer.
    func serverRequestFailed(_ error: any Error) {
        guard let failure = CatalogAnswerRecorder.failure(for: error) else {
            reportAnswer()
            return
        }
        reportFailure(failure)
    }
}

nonisolated extension SearchNetworkState {
    init(_ availability: CatalogAvailability) {
        switch availability {
        case .notConfigured, .unknown: self = .unknown
        case .offline: self = .offline
        case .unreachable: self = .unreachable
        case .available: self = .online
        }
    }
}
