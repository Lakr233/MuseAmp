//
//  ServerAvailabilityMonitorTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation
@testable import MuseAmp
import Testing

@MainActor
struct ServerAvailabilityMonitorTests {
    // MARK: NetworkMonitor

    @Test
    func `a first report of no network marks the path as reported`() {
        let monitor = NetworkMonitor(startsMonitoring: false)
        #expect(!monitor.hasReported)
        #expect(monitor.connectionType == .none)

        // Launch in airplane mode: the type equals the initial value.
        monitor.handlePathUpdate(.none)
        #expect(monitor.hasReported)
        #expect(monitor.connectionType == .none)
    }

    @Test
    func `the connection type is published before the first report`() {
        let monitor = NetworkMonitor(startsMonitoring: false)
        var typeWhenReported: NetworkMonitor.ConnectionType?
        var cancellables: Set<AnyCancellable> = []
        monitor.hasReportedPublisher
            .dropFirst()
            .sink { [weak monitor] _ in typeWhenReported = monitor?.connectionType }
            .store(in: &cancellables)

        monitor.handlePathUpdate(.wifi)
        #expect(typeWhenReported == .wifi)
        #expect(monitor.connectionType == .wifi)
    }

    // MARK: Availability

    @Test
    func `the state table`() {
        typealias Monitor = ServerAvailabilityMonitor
        #expect(Monitor.compute(hasConfiguredServer: false, hasReported: true, connection: .wifi, lastRequestFailedWithoutAnswer: false) == .notConfigured)
        #expect(Monitor.compute(hasConfiguredServer: true, hasReported: false, connection: .none, lastRequestFailedWithoutAnswer: false) == .unknown)
        #expect(Monitor.compute(hasConfiguredServer: true, hasReported: true, connection: .none, lastRequestFailedWithoutAnswer: true) == .offline)
        #expect(Monitor.compute(hasConfiguredServer: true, hasReported: true, connection: .cellular, lastRequestFailedWithoutAnswer: true) == .unreachable)
        #expect(Monitor.compute(hasConfiguredServer: true, hasReported: true, connection: .wifi, lastRequestFailedWithoutAnswer: false) == .available)
    }

    @Test
    func `unknown until the path is reported, then offline or available`() {
        let network = FakeNetworkPath()
        let monitor = ServerAvailabilityMonitor(network: network, hasConfiguredServer: { true }, notificationCenter: NotificationCenter())
        #expect(monitor.availability == .unknown)
        network.report(.none)
        #expect(monitor.availability == .offline)
        network.report(.wifi)
        #expect(monitor.availability == .available)
    }

    @Test
    func `only failures without an answer make the server unreachable`() {
        let network = FakeNetworkPath()
        network.report(.wifi)
        let monitor = ServerAvailabilityMonitor(network: network, hasConfiguredServer: { true }, notificationCenter: NotificationCenter())
        var answers = 0
        var cancellables: Set<AnyCancellable> = []
        monitor.serverAnswerPublisher.sink { answers += 1 }.store(in: &cancellables)

        monitor.reportFailure(.server)
        monitor.reportFailure(.invalidAnswer)
        monitor.reportFailure(.cancelled)
        #expect(monitor.availability == .available)

        monitor.reportFailure(.transport)
        #expect(monitor.availability == .unreachable)

        monitor.reportAnswer()
        #expect(monitor.availability == .available)
        #expect(answers == 1)
    }

    @Test
    func `a new network path clears unreachable`() {
        let network = FakeNetworkPath()
        network.report(.wifi)
        let monitor = ServerAvailabilityMonitor(network: network, hasConfiguredServer: { true }, notificationCenter: NotificationCenter())
        monitor.reportFailure(.transport)
        #expect(monitor.availability == .unreachable)
        network.report(.cellular)
        #expect(monitor.availability == .available)
    }

    @Test
    func `a server set up later is noticed`() {
        let network = FakeNetworkPath()
        network.report(.wifi)
        var configured = false
        let center = NotificationCenter()
        let monitor = ServerAvailabilityMonitor(network: network, hasConfiguredServer: { configured }, notificationCenter: center)
        #expect(monitor.availability == .notConfigured)
        configured = true
        center.post(name: .serverConfigurationDidChange, object: nil)
        #expect(monitor.availability == .available)
    }
}
