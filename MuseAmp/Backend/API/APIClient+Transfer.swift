//
//  APIClient+Transfer.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

extension APIClient {
    nonisolated func authenticateTransfer(
        endpoint: SyncEndpoint,
        password: String,
        deviceName: String,
    ) async throws -> String {
        let context = "endpoint=\(endpoint.displayString)"
        return try await performLoggedTransfer(
            operation: "authenticateTransfer",
            context: context,
            success: { _ in context },
        ) {
            let body = SyncAuthRequest(password: password, deviceName: deviceName)
            let (data, statusCode) = try await performTransferRequest(
                endpoint: endpoint,
                path: "/auth",
                method: "POST",
                token: nil,
                body: body,
                requireStatusOK: false,
            )
            guard statusCode == 200 else {
                let message = if let authResponse = try? JSONDecoder().decode(SyncAuthResponse.self, from: data) {
                    authResponse.message
                } else {
                    String(data: data, encoding: .utf8)
                }
                throw SyncTransferError.httpFailure(statusCode, message)
            }
            let authResponse = try JSONDecoder().decode(SyncAuthResponse.self, from: data)
            guard authResponse.success else {
                throw SyncTransferError.httpFailure(statusCode, authResponse.message)
            }
            guard let token = authResponse.token, !token.isEmpty else {
                throw SyncTransferError.missingAuthToken
            }
            return token
        }
    }

    nonisolated func fetchTransferManifest(
        endpoint: SyncEndpoint,
        token: String,
    ) async throws -> SyncManifest {
        let context = "endpoint=\(endpoint.displayString)"
        return try await performLoggedTransfer(
            operation: "fetchTransferManifest",
            context: context,
            success: { "\(context) entries=\($0.entries.count)" },
        ) {
            let (data, _) = try await performTransferRequest(
                endpoint: endpoint,
                path: "/manifest",
                method: "GET",
                token: token,
            )
            let manifest = try JSONDecoder().decode(SyncManifest.self, from: data)
            guard SyncConstants.isCompatible(protocolVersion: manifest.protocolVersion) else {
                throw SyncTransferError.unsupportedProtocolVersion(manifest.protocolVersion)
            }
            return manifest
        }
    }

    nonisolated func reportTransferCompletion(
        endpoint: SyncEndpoint,
        token: String,
        alreadyInLibraryTrackCount: Int,
    ) async throws {
        let context = "endpoint=\(endpoint.displayString)"
        try await performLoggedTransfer(
            operation: "reportTransferCompletion",
            context: context,
            success: { _ in "\(context) alreadyInLibrary=\(alreadyInLibraryTrackCount)" },
        ) {
            _ = try await performTransferRequest(
                endpoint: endpoint,
                path: "/complete",
                method: "POST",
                token: token,
                body: SyncTransferCompletion(alreadyInLibraryTrackCount: alreadyInLibraryTrackCount),
            )
        }
    }

    nonisolated func downloadTransferTrack(
        endpoint: SyncEndpoint,
        token: String,
        entry: SyncManifestEntry,
        to destinationURL: URL,
    ) async throws -> URL {
        let trackContext = "trackID=\(entry.trackID)"
        do {
            _ = try await performLoggedTransfer(
                operation: "downloadTransferTrack",
                context: "endpoint=\(endpoint.displayString) \(trackContext)",
                errorContext: trackContext,
                success: { (bytes: Int) in "\(trackContext) bytes=\(bytes)" },
            ) {
                let (data, _) = try await performTransferRequest(
                    endpoint: endpoint,
                    path: "/track/\(entry.trackID)",
                    method: "GET",
                    token: token,
                )
                try FileManager.default.createDirectory(
                    at: destinationURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true,
                )
                try data.write(to: destinationURL, options: .atomic)
                return data.count
            }
            return destinationURL
        } catch {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try? FileManager.default.removeItem(at: destinationURL)
            }
            throw error
        }
    }
}

private nonisolated extension APIClient {
    func performLoggedTransfer<T>(
        operation: String,
        context: String,
        errorContext: String? = nil,
        success: (T) -> String,
        work: () async throws -> T,
    ) async throws -> T {
        AppLog.verbose(self, "\(operation) \(context)")
        do {
            let result = try await work()
            AppLog.info(self, "\(operation) succeeded \(success(result))")
            return result
        } catch {
            AppLog.error(self, "\(operation) failed \(errorContext ?? context) error=\(error.localizedDescription)")
            throw error
        }
    }

    func performTransferRequest(
        endpoint: SyncEndpoint,
        path: String,
        method: String,
        token: String?,
        body: (any Encodable)? = nil,
        requireStatusOK: Bool = true,
    ) async throws -> (data: Data, statusCode: Int) {
        guard let url = endpoint.url(path: path) else {
            throw SyncTransferError.invalidServerResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await performRequest(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SyncTransferError.invalidServerResponse
        }
        if requireStatusOK, httpResponse.statusCode != 200 {
            throw SyncTransferError.httpFailure(
                httpResponse.statusCode,
                String(data: data, encoding: .utf8),
            )
        }
        return (data, httpResponse.statusCode)
    }
}
