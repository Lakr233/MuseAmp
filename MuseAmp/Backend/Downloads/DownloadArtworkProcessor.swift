//
//  DownloadArtworkProcessor.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

@preconcurrency import AVFoundation
import Foundation
import MuseAmpDatabaseKit

enum DownloadArtworkProcessor {
    private static let logger = "DownloadArtworkProcessor"
    /// How long one metadata rewrite may take before it counts as hung.
    /// Tests raise it for their scope: on a loaded CI runner the first rewrite
    /// of a process alone can take most of 30 s.
    nonisolated static let exportTimeoutScope = TaskLocal<TimeInterval>(wrappedValue: 30)
    nonisolated static var defaultExportTimeout: TimeInterval {
        exportTimeoutScope.get()
    }

    nonisolated enum ProcessingError: LocalizedError {
        case exportSessionUnavailable
        case unsupportedFileType(String)
        case exportFailed
        case exportTimedOut
        case fileUnreadable

        var errorDescription: String? {
            switch self {
            case .exportSessionUnavailable:
                "Unable to create export session"
            case let .unsupportedFileType(pathExtension):
                "Unsupported audio file type: \(pathExtension)"
            case .exportFailed:
                "Artwork export did not complete"
            case .exportTimedOut:
                "Export session timed out"
            case .fileUnreadable:
                "File is not readable or metadata cannot be loaded"
            }
        }
    }

    static func cachedArtworkData(
        trackID: String,
        artworkURL: URL,
        locations: LibraryPaths,
        session: URLSession,
    ) async throws -> Data {
        let cacheURL = locations.artworkCacheURL(for: trackID)
        if FileManager.default.fileExists(atPath: cacheURL.path) {
            return try Data(contentsOf: cacheURL)
        }

        let (data, _) = try await session.data(for: URLRequest(url: artworkURL))
        try data.write(to: cacheURL, options: .atomic)
        return data
    }

    static func embedArtwork(
        _ artworkData: Data,
        into fileURL: URL,
        timeout: TimeInterval = defaultExportTimeout,
    ) async throws {
        try await rewriteMetadata(in: fileURL, timeout: timeout) { existing in
            existing.filter { !AVMetadataHelper.isArtwork($0) } + artworkMetadataItems(data: artworkData)
        }
    }

    static func rewriteMetadata(
        in fileURL: URL,
        timeout: TimeInterval = defaultExportTimeout,
        transform: @escaping @MainActor ([AVMetadataItem]) async throws -> [AVMetadataItem],
    ) async throws {
        guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
            throw ProcessingError.fileUnreadable
        }
        try await withOverallTimeout(seconds: timeout) {
            try await performRewriteMetadata(in: fileURL, exportTimeout: timeout, transform: transform)
        }
    }

    static func withOverallTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T,
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            _withOverallTimeout(seconds: seconds, operation: operation) { result in
                continuation.resume(with: result)
            }
        }
    }

    static func export(_ exportSession: AVAssetExportSession, timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            _export(exportSession, timeout: timeout) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    static func artworkMetadataItems(data: Data) -> [AVMetadataItem] {
        [
            AVMetadataHelper.metadataItem(
                .commonIdentifierArtwork,
                value: data as NSData,
                dataType: kCMMetadataBaseDataType_JPEG,
            ),
            AVMetadataHelper.metadataItem(
                .iTunesMetadataCoverArt,
                value: data as NSData,
                dataType: kCMMetadataBaseDataType_JPEG,
            ),
        ]
    }
}

private extension DownloadArtworkProcessor {
    static func performRewriteMetadata(
        in fileURL: URL,
        exportTimeout: TimeInterval,
        transform: @MainActor ([AVMetadataItem]) async throws -> [AVMetadataItem],
    ) async throws {
        let asset = AVURLAsset(url: fileURL)
        guard await (try? asset.load(.isReadable)) == true else {
            throw ProcessingError.fileUnreadable
        }
        guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw ProcessingError.exportSessionUnavailable
        }

        let outputFileType = try resolveOutputFileType(for: fileURL, supportedTypes: exportSession.supportedFileTypes)
        let existingMetadata = try await AVMetadataHelper.collectMetadataItems(from: asset)
        let metadata = try await transform(existingMetadata)

        let tempURL = fileURL.deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(fileURL.pathExtension)
        removeTempFileIfNeeded(at: tempURL, label: "stale ")

        exportSession.outputURL = tempURL
        exportSession.outputFileType = outputFileType
        exportSession.metadata = metadata
        exportSession.shouldOptimizeForNetworkUse = false

        do {
            try await export(exportSession, timeout: exportTimeout)
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
        } catch {
            removeTempFileIfNeeded(at: tempURL, label: "")
            throw error
        }
    }

    static func removeTempFileIfNeeded(at url: URL, label: String) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            AppLog.error(logger, "Failed to remove \(label)temp file: \(url.path) error=\(error.localizedDescription)")
        }
    }

    nonisolated static func _withOverallTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T,
        completion: @escaping @Sendable (Result<T, any Error>) -> Void,
    ) {
        let once = OnceGuard()
        let worker = Task(priority: .utility) { try await operation() }

        var timeoutWork: DispatchWorkItem?
        if seconds > 0 {
            let work = DispatchWorkItem {
                worker.cancel()
                once.perform { completion(.failure(ProcessingError.exportTimedOut)) }
            }
            timeoutWork = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: work)
        }

        Task(priority: .utility) {
            do {
                let result = try await worker.value
                timeoutWork?.cancel()
                once.perform { completion(.success(result)) }
            } catch {
                timeoutWork?.cancel()
                once.perform { completion(.failure(error)) }
            }
        }
    }

    // nonisolated: the timeout work item runs on a global queue. Inheriting
    // the default MainActor isolation makes Swift trap when it fires.
    nonisolated static func _export(
        _ exportSession: AVAssetExportSession,
        timeout: TimeInterval,
        completion: @escaping @Sendable ((any Error)?) -> Void,
    ) {
        let sessionBox = UncheckedSendableBox(exportSession)
        let once = OnceGuard()

        var timeoutWork: DispatchWorkItem?
        if timeout > 0 {
            let work = DispatchWorkItem { [weak sessionBox] in
                // Claim the result before cancelling: cancelExport can run the
                // completion handler first, which would report a plain
                // cancellation instead of the timeout.
                once.perform { completion(ProcessingError.exportTimedOut) }
                sessionBox?.value.cancelExport()
            }
            timeoutWork = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: work)
        }

        let capturedTimeoutWork = timeoutWork
        sessionBox.value.exportAsynchronously { [once, sessionBox] in
            capturedTimeoutWork?.cancel()
            once.perform {
                switch sessionBox.value.status {
                case .completed:
                    completion(nil)
                case .failed:
                    completion(sessionBox.value.error ?? ProcessingError.exportFailed)
                case .cancelled:
                    completion(sessionBox.value.error ?? CancellationError())
                default:
                    completion(sessionBox.value.error ?? ProcessingError.exportFailed)
                }
            }
        }
    }

    static func resolveOutputFileType(for fileURL: URL, supportedTypes: [AVFileType]) throws -> AVFileType {
        let pathExtension = fileURL.pathExtension.lowercased()
        let preferredType: AVFileType? = switch pathExtension {
        case "m4a": .m4a
        case "mp4": .mp4
        default: nil
        }

        if let preferredType, supportedTypes.contains(preferredType) {
            return preferredType
        }
        if let firstSupportedType = supportedTypes.first {
            return firstSupportedType
        }

        throw ProcessingError.unsupportedFileType(pathExtension)
    }
}
