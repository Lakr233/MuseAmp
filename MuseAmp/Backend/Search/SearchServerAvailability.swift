//
//  SearchServerAvailability.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation

/// What search needs to know about the network and the server. The app
/// passes `ServerAvailabilityMonitor`, so that search and the album page
/// agree on offline versus unreachable (critique 7); tests pass a fake.
@MainActor
protocol SearchServerAvailability: AnyObject {
    /// Current value first, then each change.
    var availabilityPublisher: CurrentValueSubject<CatalogAvailability, Never> { get }
    /// A server search request got an answer.
    func serverRequestSucceeded()
    /// A server search request failed with `error`.
    func serverRequestFailed(_ error: any Error)
}

extension ServerAvailabilityMonitor: SearchServerAvailability {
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
