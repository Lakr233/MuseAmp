//
//  SyncBonjourBrowser.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

@MainActor
final class SyncBonjourBrowser: NSObject {
    var onDevicesChanged: (([DiscoveredDevice]) -> Void) = { _ in }

    private let browser = NetServiceBrowser()
    private var servicesByName: [String: NetService] = [:]
    private(set) var devicesByName: [String: DiscoveredDevice] = [:]
    private var isSearching = false

    override init() {
        super.init()
        browser.delegate = self
    }

    var devices: [DiscoveredDevice] {
        devicesByName.values.sorted { lhs, rhs in
            if lhs.deviceName == rhs.deviceName {
                return lhs.serviceName.localizedCaseInsensitiveCompare(rhs.serviceName) == .orderedAscending
            }
            return lhs.deviceName.localizedCaseInsensitiveCompare(rhs.deviceName) == .orderedAscending
        }
    }

    func start() {
        guard !isSearching else {
            return
        }
        isSearching = true
        browser.searchForServices(
            ofType: SyncConstants.bonjourType,
            inDomain: "local.",
        )
    }

    func stop() {
        guard isSearching || !servicesByName.isEmpty else {
            return
        }
        isSearching = false
        browser.stop()
        for service in servicesByName.values {
            service.stop()
            service.delegate = nil
        }
        servicesByName.removeAll()
        devicesByName.removeAll()
        notify()
    }

    func resolveService(named serviceName: String) async -> DiscoveredDevice? {
        if let cached = devicesByName[serviceName] {
            return cached
        }

        let resolver = NetServiceResolver(
            service: NetService(
                domain: "local.",
                type: SyncConstants.bonjourType,
                name: serviceName,
            ),
        )
        let resolved = await resolver.resolve()
        if let resolved,
           resolved.role == .sender,
           resolved.isCompatibleProtocolVersion
        {
            devicesByName[serviceName] = resolved
            notify()
            return resolved
        }
        return nil
    }
}

private extension SyncBonjourBrowser {
    func updateDevice(for service: NetService) {
        let device = Self.makeDiscoveredDevice(from: service)
        guard device.role == .sender, device.isCompatibleProtocolVersion else {
            if !device.isCompatibleProtocolVersion {
                AppLog.warning(
                    self,
                    "updateDevice incompatible protocol name=\(service.name) version=\(device.protocolVersion ?? "nil") expected=\(SyncConstants.protocolVersion)",
                )
            }
            devicesByName.removeValue(forKey: service.name)
            notify()
            return
        }
        devicesByName[service.name] = device
        notify()
    }

    func notify() {
        onDevicesChanged(devices)
    }

    static func makeDiscoveredDevice(from service: NetService) -> DiscoveredDevice {
        let txtRecord = service.txtRecordData().map(NetService.dictionary(fromTXTRecord:)) ?? [:]
        let txtValue: (String) -> String? = { key in
            txtRecord[key].flatMap { String(data: $0, encoding: .utf8) }
        }
        let role = txtValue("role").flatMap(SyncPeerRole.init(rawValue:)) ?? .sender
        let protocolVersion = txtValue("protocolVersion")
        let endpoints = makeEndpoints(from: service)
        let hostName = service.hostName.map(SyncEndpoint.normalizeHost(_:))
        let preferredEndpoint = hostName.map { SyncEndpoint(host: $0, port: service.port) }
            ?? endpoints.first
        let deviceName = txtValue("deviceName") ?? service.name
        return DiscoveredDevice(
            serviceName: service.name,
            deviceName: deviceName,
            protocolVersion: protocolVersion,
            role: role,
            preferredEndpoint: preferredEndpoint,
            fallbackEndpoints: endpoints,
            port: service.port,
        )
    }

    static func makeEndpoints(from service: NetService) -> [SyncEndpoint] {
        var endpoints: [SyncEndpoint] = []

        if let hostName = service.hostName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !hostName.isEmpty
        {
            endpoints.append(SyncEndpoint(host: hostName, port: service.port))
        }

        for address in service.addresses ?? [] {
            let endpoint: SyncEndpoint? = address.withUnsafeBytes { rawBuffer in
                guard rawBuffer.count >= MemoryLayout<sockaddr>.size,
                      let baseAddress = rawBuffer.baseAddress?.assumingMemoryBound(to: sockaddr.self)
                else {
                    return nil
                }
                let family = baseAddress.pointee.sa_family
                let requiredSize = family == UInt8(AF_INET6)
                    ? MemoryLayout<sockaddr_in6>.size
                    : MemoryLayout<sockaddr_in>.size
                guard rawBuffer.count >= requiredSize else {
                    return nil
                }
                return SyncEndpoint(sockaddr: baseAddress, port: service.port)
            }
            if let endpoint {
                endpoints.append(endpoint)
            }
        }

        return endpoints.orderedUnique()
    }

    final class NetServiceResolver: NSObject, NetServiceDelegate {
        private let service: NetService
        private var continuation: CheckedContinuation<DiscoveredDevice?, Never>?

        init(service: NetService) {
            self.service = service
            super.init()
            service.delegate = self
        }

        func resolve() async -> DiscoveredDevice? {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                service.resolve(withTimeout: 5)
            }
        }

        func netServiceDidResolveAddress(_ sender: NetService) {
            continuation?.resume(
                returning: SyncBonjourBrowser.makeDiscoveredDevice(from: sender),
            )
            continuation = nil
        }

        func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
            AppLog.warning(self, "resolve failed name=\(sender.name) error=\(errorDict)")
            continuation?.resume(returning: nil)
            continuation = nil
        }
    }
}

extension SyncBonjourBrowser: NetServiceBrowserDelegate, NetServiceDelegate {
    func netServiceBrowserWillSearch(_ browser: NetServiceBrowser) {
        AppLog.info(self, "Bonjour browser started \(browser)")
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        AppLog.error(self, "Bonjour browser failed \(browser) error=\(errorDict)")
    }

    func netServiceBrowser(
        _: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool,
    ) {
        AppLog.verbose(self, "Bonjour found service name=\(service.name)")
        servicesByName[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
        if !moreComing {
            notify()
        }
    }

    func netServiceBrowser(
        _: NetServiceBrowser,
        didRemove service: NetService,
        moreComing: Bool,
    ) {
        AppLog.verbose(self, "Bonjour removed service name=\(service.name)")
        servicesByName.removeValue(forKey: service.name)
        devicesByName.removeValue(forKey: service.name)
        service.stop()
        service.delegate = nil
        if !moreComing {
            notify()
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        updateDevice(for: sender)
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        AppLog.warning(self, "Bonjour resolve failed name=\(sender.name) error=\(errorDict)")
    }
}

final class SyncBonjourAdvertiser: NSObject {
    private var service: NetService?

    func start(
        serviceName: String,
        deviceName: String,
        port: Int,
        role: SyncPeerRole = .sender,
    ) {
        stop()

        let service = NetService(
            domain: "local.",
            type: SyncConstants.bonjourType,
            name: serviceName,
            port: Int32(port),
        )
        service.delegate = self
        service.setTXTRecord(
            NetService.data(fromTXTRecord: [
                "deviceName": Data(deviceName.utf8),
                "protocolVersion": Data(SyncConstants.protocolVersion.utf8),
                "role": Data(role.rawValue.utf8),
            ]),
        )
        service.publish(options: [.noAutoRename])
        self.service = service
    }

    func stop() {
        service?.stop()
        service?.delegate = nil
        service = nil
    }
}

extension SyncBonjourAdvertiser: NetServiceDelegate {
    func netServiceDidPublish(_ sender: NetService) {
        AppLog.info(self, "Bonjour publish succeeded name=\(sender.name)")
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        AppLog.error(self, "Bonjour publish failed name=\(sender.name) error=\(errorDict)")
    }
}

enum SyncBonjourIdentity {
    private static let tokenLength = 6
    private static let maxServiceNameUTF8Bytes = 63

    static func makeToken() -> String {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        return String(raw.prefix(tokenLength)).uppercased()
    }

    static func makeAdvertisedServiceName(
        baseName: String,
        token: String,
    ) -> String {
        let separator = "-"
        let normalizedToken = token.uppercased()
        let reservedBytes = separator.utf8.count + normalizedToken.utf8.count
        let availableNameBytes = max(1, maxServiceNameUTF8Bytes - reservedBytes)
        let truncated = normalizedDisplayBaseName(baseName).truncatedToUTF8ByteLimit(availableNameBytes)
        let truncatedBaseName = truncated.isEmpty ? "Muse Amp" : truncated
        return truncatedBaseName + separator + normalizedToken
    }

    static func makeAdvertisedDeviceName(
        baseName: String,
        token: String,
    ) -> String {
        normalizedDisplayBaseName(baseName) + " [" + token.uppercased() + "]"
    }

    private static func normalizedDisplayBaseName(_ baseName: String) -> String {
        let collapsed = baseName
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? "Muse Amp Device" : collapsed
    }
}
