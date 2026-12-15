//
//  SyncServer.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpDatabaseKit
import Network

final nonisolated class SyncServer: @unchecked Sendable {
    nonisolated struct RunningServer {
        let port: Int
        let serviceName: String
        let preferredEndpoints: [SyncEndpoint]
    }

    private let serviceName: String
    private let password: String
    private let manifest: SyncManifest
    private let preparedFiles: [String: URL]
    private let onProgress: (@Sendable (SyncSenderTransferProgress) -> Void)?
    private let queue = DispatchQueue(label: "wiki.qaq.MuseAmp.sync.server")

    private var listener: NWListener?
    private var connectionIDs: [ObjectIdentifier: NWConnection] = [:]
    private var receiverNamesByToken: [String: String] = [:]
    private var completedTrackIDs = Set<String>()

    init(
        serviceName: String,
        password: String,
        manifest: SyncManifest,
        preparedFiles: [String: URL],
        onProgress: (@Sendable (SyncSenderTransferProgress) -> Void)? = nil,
    ) {
        self.serviceName = serviceName
        self.password = password
        self.manifest = manifest
        self.preparedFiles = preparedFiles
        self.onProgress = onProgress
    }

    func start() async throws -> RunningServer {
        if let listener, let port = listener.port?.rawValue {
            return makeRunningServer(port: Int(port))
        }

        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }

        let once = OnceGuard()
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard let self,
                          let port = listener.port?.rawValue
                    else {
                        once.perform {
                            continuation.resume(throwing: SyncTransferError.invalidServerResponse)
                        }
                        return
                    }
                    let runningServer = makeRunningServer(port: Int(port))
                    AppLog.info(
                        self,
                        "Sync server ready service=\(serviceName) port=\(port)",
                    )
                    once.perform {
                        continuation.resume(returning: runningServer)
                    }

                case let .failed(error):
                    AppLog.error(self ?? "SyncServer", "listener failed: \(error)")
                    once.perform {
                        continuation.resume(throwing: error)
                    }

                default:
                    break
                }
            }

            listener.start(queue: queue)
        }
    }

    func stop() async {
        AppLog.info(self, "Sync server stopping")
        // listener and connectionIDs are otherwise only touched by callbacks
        // running on `queue`; hop there so stop cannot race them.
        await withCheckedContinuation { continuation in
            queue.async {
                self.listener?.stateUpdateHandler = nil
                self.listener?.newConnectionHandler = nil
                self.listener?.cancel()
                self.listener = nil

                for connection in self.connectionIDs.values {
                    connection.cancel()
                }
                self.connectionIDs.removeAll()
                self.receiverNamesByToken.removeAll()
                continuation.resume()
            }
        }
    }
}

private nonisolated extension SyncServer {
    nonisolated enum HTTPStatus: Int {
        case ok = 200
        case badRequest = 400
        case unauthorized = 401
        case notFound = 404
        case internalServerError = 500

        var reasonPhrase: String {
            switch self {
            case .ok:
                "OK"
            case .badRequest:
                "Bad Request"
            case .unauthorized:
                "Unauthorized"
            case .notFound:
                "Not Found"
            case .internalServerError:
                "Internal Server Error"
            }
        }
    }

    nonisolated func makeRunningServer(port: Int) -> RunningServer {
        RunningServer(
            port: port,
            serviceName: serviceName,
            preferredEndpoints: Self.preferredEndpoints(port: port),
        )
    }

    nonisolated func accept(_ connection: NWConnection) {
        let identifier = ObjectIdentifier(connection)
        connectionIDs[identifier] = connection
        AppLog.verbose(self, "accept connection id=\(identifier.debugDescription) active=\(connectionIDs.count)")
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else {
                return
            }
            switch state {
            case let .failed(error):
                AppLog.warning(self, "connection failed id=\(ObjectIdentifier(connection).debugDescription) error=\(error)")
                fallthrough
            case .cancelled:
                connectionIDs.removeValue(forKey: ObjectIdentifier(connection))
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    nonisolated func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }

            if let error {
                AppLog.error(self, "receiveRequest failed: \(error)")
                connection.cancel()
                return
            }

            switch Self.receiveOutcome(buffer: buffer, chunk: data, isComplete: isComplete) {
            case let .request(request):
                process(request, on: connection)

            case let .needMoreData(accumulated):
                receiveRequest(on: connection, buffer: accumulated)

            case let .error(body):
                sendPlainResponse(status: .badRequest, body: body, on: connection)
            }
        }
    }

    nonisolated func process(_ request: HTTPRequest, on connection: NWConnection) {
        AppLog.verbose(self, "process request method=\(request.method) path=\(request.path)")

        switch (request.method, request.path) {
        case ("POST", "/auth"):
            handleAuth(request, on: connection)

        case ("GET", "/manifest"):
            guard let receiverDeviceName = requireAuthorizedReceiver(for: request, on: connection) else {
                return
            }
            reportProgress(phase: .manifestServed, receiverDeviceName: receiverDeviceName)
            sendJSONResponse(status: .ok, payload: manifest, on: connection)

        case ("POST", "/complete"):
            guard let receiverDeviceName = requireAuthorizedReceiver(for: request, on: connection) else {
                return
            }
            handleCompletion(request, receiverDeviceName: receiverDeviceName, on: connection)

        case let ("GET", path) where path.hasPrefix("/track/"):
            guard let receiverDeviceName = requireAuthorizedReceiver(for: request, on: connection) else {
                return
            }
            handleTrack(request, receiverDeviceName: receiverDeviceName, on: connection)

        default:
            sendPlainResponse(
                status: .notFound,
                body: String(localized: "Not Found."),
                on: connection,
            )
        }
    }

    nonisolated func handleAuth(_ request: HTTPRequest, on connection: NWConnection) {
        do {
            let authRequest = try JSONDecoder().decode(SyncAuthRequest.self, from: request.body)
            if authRequest.password == password {
                let token = UUID().uuidString
                receiverNamesByToken[token] = authRequest.deviceName
                AppLog.info(
                    self,
                    "handleAuth succeeded receiver=\(sanitizedLogText(authRequest.deviceName))",
                )
                reportProgress(phase: .receiverConnected, receiverDeviceName: authRequest.deviceName)
                sendJSONResponse(
                    status: .ok,
                    payload: SyncAuthResponse(success: true, token: token, message: nil),
                    on: connection,
                )
                return
            }

            AppLog.warning(self, "handleAuth rejected incorrect password")
            sendJSONResponse(
                status: .unauthorized,
                payload: SyncAuthResponse(
                    success: false,
                    token: nil,
                    message: String(localized: "Authentication failed. Please scan the QR code again."),
                ),
                on: connection,
            )
        } catch {
            AppLog.error(self, "handleAuth decode failed: \(error.localizedDescription)")
            sendPlainResponse(
                status: .badRequest,
                body: String(localized: "Invalid auth payload."),
                on: connection,
            )
        }
    }

    nonisolated func handleCompletion(
        _ request: HTTPRequest,
        receiverDeviceName: String?,
        on connection: NWConnection,
    ) {
        let completion: SyncTransferCompletion
        do {
            completion = try JSONDecoder().decode(SyncTransferCompletion.self, from: request.body)
        } catch {
            AppLog.error(self, "handleCompletion decode failed: \(error.localizedDescription)")
            sendPlainResponse(
                status: .badRequest,
                body: Self.invalidRequestMessage,
                on: connection,
            )
            return
        }

        let totalTrackCount = manifest.entries.count
        let alreadyInLibraryTrackCount = min(max(completion.alreadyInLibraryTrackCount, 0), totalTrackCount)
        let deliveredTrackCount = min(completedTrackIDs.count + alreadyInLibraryTrackCount, totalTrackCount)
        AppLog.info(
            self,
            "handleCompletion served=\(completedTrackIDs.count) alreadyInLibrary=\(alreadyInLibraryTrackCount) total=\(totalTrackCount) receiver=\(sanitizedLogText(receiverDeviceName ?? "unknown"))",
        )
        reportProgress(
            phase: .completed,
            receiverDeviceName: receiverDeviceName,
            currentTrackCount: deliveredTrackCount,
        )
        sendPlainResponse(status: .ok, body: "", on: connection)
    }

    nonisolated func handleTrack(
        _ request: HTTPRequest,
        receiverDeviceName: String?,
        on connection: NWConnection,
    ) {
        let trackID = String(request.path.dropFirst("/track/".count))
        guard let fileURL = preparedFiles[trackID] else {
            sendPlainResponse(
                status: .notFound,
                body: String(localized: "Track not found."),
                on: connection,
            )
            return
        }

        do {
            let fileSize = try (FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            let handle = try FileHandle(forReadingFrom: fileURL)
            let requestedTrackCount = min(
                completedTrackIDs.count + (completedTrackIDs.contains(trackID) ? 0 : 1),
                manifest.entries.count,
            )
            reportProgress(
                phase: .sendingTrack,
                receiverDeviceName: receiverDeviceName,
                currentTrackCount: requestedTrackCount,
                currentTrackTitle: currentTrackTitle(for: trackID),
            )
            AppLog.verbose(self, "handleTrack begin trackID=\(trackID) path=\(fileURL.lastPathComponent)")
            let headerString = responseHeader(
                status: .ok,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Length": "\(fileSize)",
                    "Connection": "close",
                ],
            )
            connection.send(content: Data(headerString.utf8), completion: .contentProcessed { [weak self] error in
                if let error {
                    AppLog.error(self ?? "SyncServer", "send header failed: \(error)")
                    try? handle.close()
                    connection.cancel()
                    return
                }
                guard let self else {
                    try? handle.close()
                    connection.cancel()
                    return
                }
                streamChunk(
                    from: handle,
                    trackID: trackID,
                    receiverDeviceName: receiverDeviceName,
                    over: connection,
                )
            })
        } catch {
            AppLog.error(self, "handleTrack failed trackID=\(trackID) error=\(error.localizedDescription)")
            sendPlainResponse(
                status: .internalServerError,
                body: error.localizedDescription,
                on: connection,
            )
        }
    }

    nonisolated func requireAuthorizedReceiver(
        for request: HTTPRequest,
        on connection: NWConnection,
    ) -> String? {
        if let authorization = request.headers["authorization"],
           authorization.hasPrefix("Bearer "),
           let receiverDeviceName = receiverNamesByToken[String(authorization.dropFirst("Bearer ".count))]
        {
            return receiverDeviceName
        }
        sendPlainResponse(
            status: .unauthorized,
            body: String(localized: "Unauthorized."),
            on: connection,
        )
        return nil
    }

    nonisolated func streamChunk(
        from handle: FileHandle,
        trackID: String,
        receiverDeviceName: String?,
        over connection: NWConnection,
    ) {
        let data = handle.readData(ofLength: 64 * 1024)
        guard !data.isEmpty else {
            try? handle.close()
            reportTrackCompletion(
                trackID: trackID,
                receiverDeviceName: receiverDeviceName,
            )
            connection.cancel()
            return
        }

        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error {
                AppLog.error(self ?? "SyncServer", "streamChunk failed: \(error)")
                try? handle.close()
                connection.cancel()
                return
            }
            guard let self else {
                try? handle.close()
                connection.cancel()
                return
            }
            streamChunk(
                from: handle,
                trackID: trackID,
                receiverDeviceName: receiverDeviceName,
                over: connection,
            )
        })
    }

    nonisolated func currentTrackTitle(for trackID: String) -> String? {
        guard let entry = manifest.entries.first(where: { $0.trackID == trackID }) else {
            return nil
        }
        return "\(entry.artistName) - \(entry.title)"
    }

    nonisolated func reportTrackCompletion(
        trackID: String,
        receiverDeviceName: String?,
    ) {
        completedTrackIDs.insert(trackID)
        let completedTrackCount = min(completedTrackIDs.count, manifest.entries.count)
        AppLog.info(
            self,
            "reportTrackCompletion trackID=\(trackID) completed=\(completedTrackCount)/\(manifest.entries.count) receiver=\(sanitizedLogText(receiverDeviceName ?? "unknown"))",
        )
        guard completedTrackCount == manifest.entries.count else {
            return
        }

        AppLog.info(
            self,
            "reportTrackCompletion allTracksServed total=\(manifest.entries.count) receiver=\(sanitizedLogText(receiverDeviceName ?? "unknown"))",
        )
        reportProgress(
            phase: .completed,
            receiverDeviceName: receiverDeviceName,
            currentTrackCount: completedTrackCount,
        )
    }

    nonisolated func reportProgress(
        phase: SyncSenderTransferPhase,
        receiverDeviceName: String?,
        currentTrackCount: Int = 0,
        currentTrackTitle: String? = nil,
    ) {
        onProgress?(
            SyncSenderTransferProgress(
                phase: phase,
                receiverDeviceName: receiverDeviceName.nilIfEmpty,
                currentTrackCount: currentTrackCount,
                totalTrackCount: manifest.entries.count,
                currentTrackTitle: currentTrackTitle.nilIfEmpty,
            ),
        )
    }

    nonisolated func sendPlainResponse(
        status: HTTPStatus,
        body: String,
        on connection: NWConnection,
    ) {
        sendResponse(
            status: status,
            contentType: "text/plain; charset=utf-8",
            body: Data(body.utf8),
            on: connection,
        )
    }

    nonisolated func sendJSONResponse(
        status: HTTPStatus,
        payload: some Encodable,
        on connection: NWConnection,
    ) {
        do {
            try sendResponse(
                status: status,
                contentType: "application/json",
                body: JSONEncoder().encode(payload),
                on: connection,
            )
        } catch {
            AppLog.error(self, "sendJSONResponse encode failed: \(error.localizedDescription)")
            sendPlainResponse(
                status: .internalServerError,
                body: error.localizedDescription,
                on: connection,
            )
        }
    }

    nonisolated func sendResponse(
        status: HTTPStatus,
        contentType: String,
        body: Data,
        on connection: NWConnection,
    ) {
        var payload = Data(responseHeader(
            status: status,
            headers: [
                "Content-Type": contentType,
                "Content-Length": "\(body.count)",
                "Connection": "close",
            ],
        ).utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { [weak self] error in
            if let error {
                AppLog.error(self ?? "SyncServer", "sendResponse failed: \(error)")
            }
            connection.cancel()
        })
    }

    nonisolated func responseHeader(
        status: HTTPStatus,
        headers: [String: String],
    ) -> String {
        var lines = ["HTTP/1.1 \(status.rawValue) \(status.reasonPhrase)"]
        lines.append(contentsOf: headers.map { "\($0.key): \($0.value)" })
        lines.append("")
        lines.append("")
        return lines.joined(separator: "\r\n")
    }

    nonisolated static func preferredEndpoints(port: Int) -> [SyncEndpoint] {
        var endpoints: [SyncEndpoint] = []

        if let hostName = ProcessInfo.processInfo.hostName.nilIfEmpty {
            endpoints.append(SyncEndpoint(host: hostName, port: port))
        }

        var interfacePointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfacePointer) == 0, let firstAddress = interfacePointer else {
            return endpoints
        }
        defer { freeifaddrs(interfacePointer) }

        for pointer in sequence(first: firstAddress, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            let flags = Int32(interface.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let address = interface.ifa_addr,
                  let endpoint = SyncEndpoint(sockaddr: address, port: port)
            else {
                continue
            }
            endpoints.append(endpoint)
        }

        return endpoints.orderedUnique()
    }
}
