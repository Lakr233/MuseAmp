//
//  TVSessionStateAdapter.swift
//  MuseAmpTV
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

@MainActor
final class TVSessionStateAdapter {
    enum SessionState: Equatable {
        case awaitingUpload
        case receivingTracks
        case playing
        case failed(message: String)
    }

    struct ReceivingProgress {
        let sourceDeviceName: String
        let receivedTrackCount: Int
        let totalTrackCount: Int
        let currentTrackTitle: String?
    }

    fileprivate enum TransferPhase {
        case waiting
        case connecting
        case receiving(ReceivingProgress)
        case importing(sourceDeviceName: String, currentTrackCount: Int, totalTrackCount: Int)
        case disconnected(endpoint: SyncEndpoint, token: String, manifest: SyncManifest, downloadedURLs: [URL])
        case failed(String)
    }

    private let context: TVAppContext
    private let receiverAdvertiser = SyncBonjourAdvertiser()
    private var transferPhase: TransferPhase = .waiting
    private var transferTask: Task<Void, Never>?
    private var transferReadyContinuation: CheckedContinuation<Void, Never>?

    var onStateChanged: () -> Void = {}
    var onConnectResult: (_ success: Bool, _ errorMessage: String?) -> Void = { _, _ in }

    init(context: TVAppContext) {
        self.context = context
    }

    var discoveredDevices: [DiscoveredDevice] {
        context.syncTransferSession.discoveredDevices.sorted {
            $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending
        }
    }

    var isDisconnectedTransfer: Bool {
        if case .disconnected = transferPhase {
            return true
        }
        return false
    }

    var sessionState: SessionState {
        let trackCount = context.currentSessionTrackCount
        if context.playbackController.snapshot.currentTrack != nil {
            return .playing
        }

        switch transferPhase {
        case .receiving, .importing:
            return .receivingTracks
        case let .failed(message) where trackCount == 0:
            return .failed(message: message)
        case let .disconnected(_, _, manifest, _) where trackCount == 0:
            let playlistName = manifest.session?.playlistName ?? ""
            return .failed(message: String(localized: "Connection lost while receiving \"\(playlistName)\"."))
        case .waiting, .connecting, .failed, .disconnected:
            return trackCount > 0 ? .playing : .awaitingUpload
        }
    }

    var receivingTracksContent: ReceivingProgress? {
        switch transferPhase {
        case let .receiving(progress):
            progress
        case let .importing(sourceDeviceName, currentTrackCount, totalTrackCount):
            ReceivingProgress(
                sourceDeviceName: sourceDeviceName,
                receivedTrackCount: currentTrackCount,
                totalTrackCount: totalTrackCount,
                currentTrackTitle: String(localized: "Saving playlist session"),
            )
        case .waiting, .connecting, .disconnected, .failed:
            nil
        }
    }

    func activate() {
        context.syncTransferSession.onDiscoveredDevicesChanged = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onStateChanged()
            }
        }
        syncReceiverAvailability()
        onStateChanged()
    }

    func refreshDiscovery() {
        switch transferPhase {
        case .failed, .disconnected:
            setPhase(.waiting, syncAvailability: true)
        default:
            syncReceiverAvailability()
            onStateChanged()
        }
    }

    func syncReceiverAvailability() {
        let shouldAdvertiseReceiver = switch transferPhase {
        case .connecting, .receiving, .importing, .disconnected:
            false
        case .waiting, .failed:
            context.currentSessionManifest == nil
        }

        guard shouldAdvertiseReceiver else {
            receiverAdvertiser.stop()
            context.syncTransferSession.stopBrowsing()
            return
        }

        receiverAdvertiser.start(
            serviceName: context.receiverHandshakeInfo.serviceName,
            deviceName: context.receiverHandshakeInfo.deviceName,
            port: 1,
            role: .receiver,
        )
        context.syncTransferSession.startBrowsing()
    }

    func receiverHandshakePayload() -> String? {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(context.receiverHandshakeInfo)
            var components = URLComponents()
            components.scheme = "museamp"
            components.host = "tv"
            components.queryItems = [URLQueryItem(name: "data", value: data.base64EncodedString())]
            return components.url?.absoluteString
        } catch {
            AppLog.error(self, "receiverHandshakePayload failed error=\(error)")
            return nil
        }
    }

    func connect(to device: DiscoveredDevice, password: String) {
        transferTask?.cancel()
        proceedWithTransfer()
        transferTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let endpoints = [device.preferredEndpoint].compactMap(\.self) + device.fallbackEndpoints
            await runTransfer(sourceDeviceName: device.deviceName, endpoints: endpoints, password: password)
        }
    }

    func retryTransfer() {
        guard case let .disconnected(endpoint, token, manifest, previousURLs) = transferPhase else { return }
        transferTask?.cancel()
        proceedWithTransfer()
        transferTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let session = context.syncTransferSession
            let missingEntries = await session.missingEntries(in: manifest)
            guard !Task.isCancelled else { return }
            do {
                try await downloadAndComplete(
                    session: session,
                    endpoint: endpoint,
                    token: token,
                    manifest: manifest,
                    missingEntries: missingEntries,
                    previousDownloadedURLs: previousURLs,
                    isResuming: true,
                )
            } catch {
                AppLog.error(self, "retryTransfer unexpected error: \(error)")
            }
        }
    }

    func proceedWithTransfer() {
        transferReadyContinuation?.resume()
        transferReadyContinuation = nil
    }

    func cancelTransfer() {
        stopTransfer(clearLibrary: false)
    }

    func resetSession() {
        stopTransfer(clearLibrary: true)
    }
}

private extension TVSessionStateAdapter {
    func setPhase(_ phase: TransferPhase, syncAvailability: Bool = false) {
        transferPhase = phase
        if syncAvailability {
            syncReceiverAvailability()
        }
        onStateChanged()
    }

    func stopTransfer(clearLibrary: Bool) {
        transferTask?.cancel()
        transferTask = nil
        proceedWithTransfer()
        Task { @MainActor [weak self] in
            guard let self else { return }
            if clearLibrary {
                await context.clearSessionLibrary()
            } else {
                await context.syncTransferSession.stopAll()
            }
            setPhase(.waiting, syncAvailability: true)
        }
    }

    func runTransfer(
        sourceDeviceName: String,
        endpoints: [SyncEndpoint],
        password: String,
    ) async {
        receiverAdvertiser.stop()
        setPhase(.connecting)

        let session = context.syncTransferSession
        guard !endpoints.isEmpty else {
            setPhase(.failed(SyncTransferError.noResolvableEndpoint.localizedDescription))
            return
        }

        var lastErrorMessage = SyncTransferError.noResolvableEndpoint.localizedDescription
        for endpoint in endpoints {
            guard !Task.isCancelled else { return }
            do {
                let token = try await session.authenticate(endpoint: endpoint, password: password)
                guard !Task.isCancelled else { return }
                onConnectResult(true, nil)
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled {
                        continuation.resume()
                    } else {
                        transferReadyContinuation = continuation
                    }
                }
                guard !Task.isCancelled else { return }
                try await receiveTransfer(session: session, endpoint: endpoint, token: token)
                return
            } catch {
                guard !Task.isCancelled else { return }
                AppLog.warning(
                    self,
                    "runTransfer failed endpoint=\(endpoint.displayString) source=\(sourceDeviceName) error=\(error.localizedDescription)",
                )
                lastErrorMessage = error.localizedDescription
            }
        }

        onConnectResult(false, lastErrorMessage)
        session.stopReceiver()
        setPhase(.failed(lastErrorMessage))
    }

    func receiveTransfer(
        session: SyncTransferSession,
        endpoint: SyncEndpoint,
        token: String,
    ) async throws {
        AppLog.info(self, "receiveTransfer begin endpoint=\(endpoint.displayString)")
        let manifest = try await session.fetchManifest(endpoint: endpoint, token: token)
        AppLog.info(
            self,
            "receiveTransfer manifest entries=\(manifest.entries.count) session=\(manifest.session != nil) device=\(sanitizedLogText(manifest.deviceName))",
        )
        guard !Task.isCancelled else { return }
        guard manifest.session != nil else {
            AppLog.error(self, "receiveTransfer manifest missing playlist session")
            throw SyncTransferError.invalidPlaylistSession
        }

        let missingEntries = await session.missingEntries(in: manifest)
        AppLog.info(self, "receiveTransfer missingEntries=\(missingEntries.count)/\(manifest.entries.count)")
        if missingEntries.isEmpty {
            await finalizeSession(
                session: session,
                endpoint: endpoint,
                token: token,
                manifest: manifest,
                alreadyInLibraryTrackCount: manifest.entries.count,
            )
            return
        }

        try await downloadAndComplete(
            session: session,
            endpoint: endpoint,
            token: token,
            manifest: manifest,
            missingEntries: missingEntries,
            previousDownloadedURLs: [],
            isResuming: false,
        )
    }

    func downloadAndComplete(
        session: SyncTransferSession,
        endpoint: SyncEndpoint,
        token: String,
        manifest: SyncManifest,
        missingEntries: [SyncManifestEntry],
        previousDownloadedURLs: [URL],
        isResuming: Bool,
    ) async throws {
        let completedTrackIDs = Set(previousDownloadedURLs.map { $0.deletingPathExtension().lastPathComponent })
        let remainingEntries = isResuming
            ? missingEntries.filter { !completedTrackIDs.contains($0.trackID) }
            : missingEntries

        if remainingEntries.isEmpty {
            await importAndComplete(
                session: session,
                endpoint: endpoint,
                token: token,
                manifest: manifest,
                missingEntries: missingEntries,
                downloadedURLs: previousDownloadedURLs,
            )
            return
        }

        let alreadyDownloaded = completedTrackIDs.count
        setPhase(.receiving(ReceivingProgress(
            sourceDeviceName: manifest.deviceName,
            receivedTrackCount: alreadyDownloaded,
            totalTrackCount: missingEntries.count,
            currentTrackTitle: isResuming ? String(localized: "Resuming transfer...") : nil,
        )))

        let newDownloadedURLs: [URL]
        do {
            newDownloadedURLs = try await session.downloadEntries(
                endpoint: endpoint,
                token: token,
                entries: remainingEntries,
                progress: { [weak self] current, _, entry in
                    self?.setPhase(.receiving(ReceivingProgress(
                        sourceDeviceName: manifest.deviceName,
                        receivedTrackCount: alreadyDownloaded + current,
                        totalTrackCount: missingEntries.count,
                        currentTrackTitle: String(localized: "\(entry.artistName) - \(entry.title)"),
                    )))
                },
            )
        } catch let error as SyncTransferSession.PartialDownloadError {
            AppLog.warning(self, "downloadAndComplete partial download count=\(error.downloadedURLs.count)")
            newDownloadedURLs = error.downloadedURLs
        } catch {
            guard isResuming else { throw error }
            AppLog.error(self, "downloadAndComplete resume failed: \(error)")
            newDownloadedURLs = []
        }

        guard !Task.isCancelled else { return }

        let allDownloadedURLs = previousDownloadedURLs + newDownloadedURLs
        let failureCount = remainingEntries.count - newDownloadedURLs.count
        if isLikelyDisconnect(failureCount: failureCount, requestedCount: remainingEntries.count) {
            AppLog.warning(self, "downloadAndComplete disconnect failures=\(failureCount)/\(remainingEntries.count)")
            setPhase(.disconnected(
                endpoint: endpoint,
                token: token,
                manifest: manifest,
                downloadedURLs: allDownloadedURLs,
            ))
            return
        }

        await importAndComplete(
            session: session,
            endpoint: endpoint,
            token: token,
            manifest: manifest,
            missingEntries: missingEntries,
            downloadedURLs: allDownloadedURLs,
        )
    }

    func importAndComplete(
        session: SyncTransferSession,
        endpoint: SyncEndpoint,
        token: String,
        manifest: SyncManifest,
        missingEntries: [SyncManifestEntry],
        downloadedURLs: [URL],
    ) async {
        setPhase(.importing(
            sourceDeviceName: manifest.deviceName,
            currentTrackCount: 0,
            totalTrackCount: downloadedURLs.count,
        ))

        let importResult = await session.importDownloadedFiles(
            downloadedURLs,
            progress: { [weak self] current, total in
                self?.setPhase(.importing(
                    sourceDeviceName: manifest.deviceName,
                    currentTrackCount: current,
                    totalTrackCount: total,
                ))
            },
        )

        let summary = SyncReceiveSummary(
            offeredCount: manifest.entries.count,
            requestedCount: missingEntries.count,
            downloadedCount: downloadedURLs.count,
            importResult: importResult,
        )
        AppLog.info(
            self,
            "importAndComplete done succeeded=\(importResult.succeeded) duplicates=\(importResult.duplicates) errors=\(importResult.errors) noMetadata=\(importResult.noMetadata) skipped=\(summary.skipped) failed=\(summary.failed)",
        )
        if let playlistSession = manifest.session {
            AppLog.info(self, "importAndComplete saving playlist session id=\(playlistSession.sessionID) playlist='\(sanitizedLogText(playlistSession.playlistName))'")
        }

        await finalizeSession(
            session: session,
            endpoint: endpoint,
            token: token,
            manifest: manifest,
            alreadyInLibraryTrackCount: manifest.entries.count - missingEntries.count,
        )
    }

    func finalizeSession(
        session: SyncTransferSession,
        endpoint: SyncEndpoint,
        token: String,
        manifest: SyncManifest,
        alreadyInLibraryTrackCount: Int,
    ) async {
        session.stopReceiver()
        guard await context.completeTransferredPlaylistSession(from: manifest) else {
            let message = context.takePendingSessionAlert()?.message
                ?? SyncTransferError.invalidPlaylistSession.localizedDescription
            AppLog.error(self, "finalizeSession failed message=\(message)")
            setPhase(.failed(message), syncAvailability: true)
            return
        }

        setPhase(.waiting)
        await session.reportTransferCompletion(
            endpoint: endpoint,
            token: token,
            alreadyInLibraryTrackCount: alreadyInLibraryTrackCount,
        )
    }

    func isLikelyDisconnect(failureCount: Int, requestedCount: Int) -> Bool {
        failureCount > 3 && Double(failureCount) / Double(requestedCount) > 0.5
    }
}
