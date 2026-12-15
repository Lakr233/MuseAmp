//
//  APIClient.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import SubsonicClientKit

final class APIClient: @unchecked Sendable {
    private let defaultBaseURL: URL
    private let session: URLSession
    private let stateLock = NSLock()

    private nonisolated(unsafe) var configuration: SubsonicConfiguration
    private nonisolated(unsafe) var service: SubsonicMusicService

    nonisolated var baseURL: URL {
        synchronizedState().baseURL
    }

    /// False while the placeholder server is in place; every request then
    /// fails with "No server configured".
    nonisolated var hasConfiguredServer: Bool {
        baseURL.host != AppPreferences.defaultAPIBaseURL.host
    }

    init(
        baseURL: URL,
        session: URLSession = .shared,
    ) {
        defaultBaseURL = baseURL
        self.session = session

        let configuration = Self.resolveConfiguration(defaultBaseURL: baseURL)
        self.configuration = configuration
        service = Self.makeService(for: configuration, session: session)
    }

    nonisolated func performRequest(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    nonisolated func ping() async throws {
        try await performLogged("ping", details: "baseURL=\(baseURL.absoluteString)", success: { _ in "succeeded" }) {
            try await synchronizedState().service.ping()
        }
    }

    nonisolated func searchSongs(query: String, limit: Int, offset: Int) async throws -> [CatalogSong] {
        try await search("searchSongs", type: .song, query: query, limit: limit, offset: offset) {
            $0.results.songs?.data ?? []
        }
    }

    nonisolated func searchAlbums(query: String, limit: Int, offset: Int) async throws -> [CatalogAlbum] {
        try await search("searchAlbums", type: .album, query: query, limit: limit, offset: offset) {
            $0.results.albums?.data ?? []
        }
    }

    nonisolated func album(id: String) async throws -> CatalogAlbum? {
        try await performLogged(
            "album",
            details: "id=\(id)",
            errorDetails: "id=\(id)",
            success: { "id=\(id) found=\($0 != nil)" },
        ) {
            try await synchronizedState().service.album(id: id).firstAlbum
        }
    }

    nonisolated func song(id: String) async throws -> CatalogSong? {
        try await performLogged(
            "song",
            details: "id=\(id)",
            errorDetails: "id=\(id)",
            success: { "id=\(id) found=\($0 != nil)" },
        ) {
            try await synchronizedState().service.song(id: id).firstSong
        }
    }

    /// Pass `bypassCache` to ask the server again instead of returning the
    /// lyrics response cached earlier in this session (Reload, Rebuild).
    nonisolated func lyrics(id: String, bypassCache: Bool = false) async throws -> String {
        try await performLogged(
            "lyrics",
            details: "id=\(id) bypassCache=\(bypassCache)",
            errorDetails: "id=\(id)",
            success: { "id=\(id) length=\($0.count)" },
        ) {
            try await synchronizedState().service.lyrics(id: id, bypassCache: bypassCache).lyrics
        }
    }

    nonisolated func playback(id: String) async throws -> PlaybackInfo {
        try await performLogged(
            "playback",
            details: "id=\(id)",
            errorDetails: "id=\(id)",
            success: { "id=\(id) codec=\($0.codec)" },
        ) {
            try await synchronizedState().service.playback(id: id)
        }
    }

    nonisolated func mediaURL(from rawURL: String?, width: Int, height: Int) -> URL? {
        Self.resolveMediaURL(rawURL, width: width, height: height, baseURL: baseURL)
    }

    nonisolated static func resolveMediaURL(_ rawURL: String?, width: Int, height: Int, baseURL: URL? = nil) -> URL? {
        guard let rawURL, rawURL.isEmpty == false else {
            return nil
        }

        let resolved = Artwork.resolvedURLString(
            from: rawURL,
            width: width,
            height: height,
        )

        if resolved.hasPrefix("//") {
            return URL(string: "https:" + resolved)
        }

        guard let url = URL(string: resolved) else {
            return nil
        }
        guard url.scheme == nil else {
            return url
        }
        guard let baseURL else {
            return nil
        }
        return URL(string: resolved, relativeTo: baseURL)?.absoluteURL
    }
}

private extension APIClient {
    nonisolated func performLogged<T>(
        _ operation: String,
        details: String? = nil,
        errorDetails: String? = nil,
        success: (T) -> String,
        work: () async throws -> T,
    ) async throws -> T {
        let entrySuffix = details.map { " \($0)" } ?? ""
        AppLog.verbose(self, "\(operation)\(entrySuffix)")
        do {
            let result = try await work()
            AppLog.info(self, "\(operation) \(success(result))")
            return result
        } catch {
            let failureSuffix = errorDetails.map { " \($0)" } ?? ""
            AppLog.error(self, "\(operation) failed\(failureSuffix) error=\(error)")
            throw error
        }
    }

    nonisolated func search<T>(
        _ operation: String,
        type: SearchType,
        query: String,
        limit: Int,
        offset: Int,
        extract: (SearchResponse) -> [T],
    ) async throws -> [T] {
        try await performLogged(
            operation,
            details: "query=\(query) limit=\(limit) offset=\(offset)",
            errorDetails: "query=\(query)",
            success: { "returned \($0.count) results" },
        ) {
            let response = try await synchronizedState().service.search(
                query: query,
                type: type,
                limit: limit,
                offset: offset,
                cacheSearchResponses: true,
            )
            return extract(response)
        }
    }

    nonisolated func synchronizedState() -> (baseURL: URL, service: SubsonicMusicService) {
        stateLock.withLock {
            refreshConfigurationIfNeededLocked()
            return (configuration.baseURL, service)
        }
    }

    nonisolated func refreshConfigurationIfNeededLocked() {
        let latestConfiguration = Self.resolveConfiguration(defaultBaseURL: defaultBaseURL)
        guard latestConfiguration != configuration else {
            return
        }

        configuration = latestConfiguration
        service = Self.makeService(for: latestConfiguration, session: session)
    }

    nonisolated static func makeService(
        for configuration: SubsonicConfiguration,
        session: URLSession,
    ) -> SubsonicMusicService {
        SubsonicMusicService(
            baseURL: configuration.baseURL,
            username: configuration.username,
            password: configuration.password,
            session: session,
        )
    }

    nonisolated static func resolveConfiguration(defaultBaseURL: URL) -> SubsonicConfiguration {
        AppPreferences.currentSubsonicConfiguration
            ?? SubsonicConfiguration(baseURL: defaultBaseURL, username: "", password: "")
    }
}
