//
//  ServerAvailabilityMonitor.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation

/// The network path as `NetworkMonitor` reports it; tests pass their own.
@MainActor
protocol NetworkPathReporting: AnyObject {
    var connectionTypePublisher: CurrentValueSubject<NetworkMonitor.ConnectionType, Never> { get }
    /// False until the system has reported a path once; until then the
    /// connection type is only the initial guess.
    var hasReportedPublisher: CurrentValueSubject<Bool, Never> { get }
}

extension NetworkMonitor: NetworkPathReporting {}

/// One answer to "can server data be asked for now?", shared by the album
/// page and search so both tell offline from a server that does not answer.
///
/// - No server set up: `.notConfigured`.
/// - No path report yet: `.unknown`, so pages show loading, not offline.
/// - No network path: `.offline`.
/// - A path, but the latest request failed without an answer:
///   `.unreachable`, until a request succeeds or the path changes.
/// - Otherwise `.available`.
///
/// Server errors that come with an answer (HTTP status, Subsonic error)
/// say nothing about reachability and leave the state alone.
@MainActor
final class ServerAvailabilityMonitor {
    let availabilityPublisher: CurrentValueSubject<CatalogAvailability, Never>
    /// Fires on every successful server answer, so pages waiting to retry
    /// can try again at once.
    let serverAnswerPublisher = PassthroughSubject<Void, Never>()

    var availability: CatalogAvailability {
        availabilityPublisher.value
    }

    private let network: NetworkPathReporting
    private let hasConfiguredServer: () -> Bool
    private let notificationCenter: NotificationCenter
    private var lastRequestFailedWithoutAnswer = false
    private var cancellables: Set<AnyCancellable> = []

    /// Tests pass a notification center of their own, so another test
    /// changing the server configuration does not reach this monitor.
    init(
        network: NetworkPathReporting,
        hasConfiguredServer: @escaping () -> Bool,
        notificationCenter: NotificationCenter = .default,
    ) {
        self.network = network
        self.hasConfiguredServer = hasConfiguredServer
        self.notificationCenter = notificationCenter
        availabilityPublisher = CurrentValueSubject(Self.compute(
            hasConfiguredServer: hasConfiguredServer(),
            hasReported: network.hasReportedPublisher.value,
            connection: network.connectionTypePublisher.value,
            lastRequestFailedWithoutAnswer: false,
        ))

        network.connectionTypePublisher
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                // A new path may reach the server where the old one did not.
                self?.lastRequestFailedWithoutAnswer = false
                self?.recompute()
            }
            .store(in: &cancellables)
        network.hasReportedPublisher
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.recompute()
            }
            .store(in: &cancellables)
        notificationCenter.addObserver(
            self,
            selector: #selector(serverConfigurationDidChange),
            name: .serverConfigurationDidChange,
            object: nil,
        )
    }

    @MainActor deinit {
        notificationCenter.removeObserver(self, name: .serverConfigurationDidChange, object: nil)
    }

    /// A server request got an answer (including Subsonic error 70).
    func reportAnswer() {
        lastRequestFailedWithoutAnswer = false
        recompute()
        serverAnswerPublisher.send()
    }

    /// A server request failed. Only failures without an answer change the
    /// state.
    func reportFailure(_ failure: CatalogAnswerFailure) {
        guard failure == .transport else {
            return
        }
        lastRequestFailedWithoutAnswer = true
        recompute()
    }

    @objc private func serverConfigurationDidChange() {
        lastRequestFailedWithoutAnswer = false
        recompute()
    }

    private func recompute() {
        let next = Self.compute(
            hasConfiguredServer: hasConfiguredServer(),
            hasReported: network.hasReportedPublisher.value,
            connection: network.connectionTypePublisher.value,
            lastRequestFailedWithoutAnswer: lastRequestFailedWithoutAnswer,
        )
        guard next != availabilityPublisher.value else {
            return
        }
        availabilityPublisher.send(next)
    }

    nonisolated static func compute(
        hasConfiguredServer: Bool,
        hasReported: Bool,
        connection: NetworkMonitor.ConnectionType,
        lastRequestFailedWithoutAnswer: Bool,
    ) -> CatalogAvailability {
        guard hasConfiguredServer else {
            return .notConfigured
        }
        guard hasReported else {
            return .unknown
        }
        guard connection != .none else {
            return .offline
        }
        return lastRequestFailedWithoutAnswer ? .unreachable : .available
    }
}
