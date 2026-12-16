//
//  APIClient.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import CryptoKit
import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

final class APIClient: @unchecked Sendable {
    private let defaultBaseURL: URL
    private let session: URLSession
    private let stateLock = NSLock()

    private nonisolated(unsafe) var configuration: SubsonicConfiguration
    private nonisolated(unsafe) var service: SubsonicMusicService
    /// Set only by tests: a server that does not follow the preferences.
    private let pinnedConfiguration: SubsonicConfiguration?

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
        pinnedConfiguration = nil

        let configuration = Self.resolveConfiguration(defaultBaseURL: baseURL)
        self.configuration = configuration
        service = Self.makeService(for: configuration, session: session)
    }

    /// A client for one fixed server and account, ignoring the preferences.
    nonisolated init(pinnedConfiguration: SubsonicConfiguration, session: URLSession) {
        defaultBaseURL = pinnedConfiguration.baseURL
        self.session = session
        self.pinnedConfiguration = pinnedConfiguration
        configuration = pinnedConfiguration
        service = Self.makeService(for: pinnedConfiguration, session: session)
    }

    /// Identity of the configured server and account for stored metadata,
    /// or nil while no server is configured. A password change keeps it.
    nonisolated var catalogServerKey: CatalogServerKey? {
        guard hasConfiguredServer else {
            return nil
        }
        let configuration = synchronizedConfiguration()
        return Self.catalogServerKey(baseURL: configuration.baseURL, username: configuration.username)
    }

    /// Lowercase hex SHA-256 of `v1|scheme://host[:port]/path|username`,
    /// with the host lowercased, a default port dropped and no trailing
    /// slash. The hash keeps the host and user name out of the cache file.
    nonisolated static func catalogServerKey(baseURL: URL, username: String) -> CatalogServerKey? {
        guard let components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }
        let defaultPort = scheme == "https" ? 443 : (scheme == "http" ? 80 : nil)
        let port = components.port.flatMap { $0 == defaultPort ? nil : ":\($0)" } ?? ""
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        let identity = "v1|\(scheme)://\(host)\(port)\(path)|\(username)"
        let digest = SHA256.hash(data: Data(identity.utf8))
        return CatalogServerKey(rawValue: digest.map { String(format: "%02x", $0) }.joined())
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

    nonisolated func searchArtists(query: String, limit: Int, offset: Int) async throws -> [CatalogArtist] {
        try await search("searchArtists", type: .artist, query: query, limit: limit, offset: offset) {
            $0.results.artists?.data ?? []
        }
    }

    /// One `search3` request for songs, albums and artists together. A zero
    /// limit leaves that type out. Never served from a cached answer. Logs
    /// the query's length only.
    nonisolated func searchCatalog(
        query: String,
        songs: SearchPageRequest,
        albums: SearchPageRequest,
        artists: SearchPageRequest,
    ) async throws -> ServerSearchResults {
        try await performLogged(
            "searchCatalog",
            details: "queryLength=\(query.count) songs=\(songs.limit)@\(songs.offset) albums=\(albums.limit)@\(albums.offset) artists=\(artists.limit)@\(artists.offset)",
            success: { "returned songs=\($0.songs.count) albums=\($0.albums.count) artists=\($0.artists.count)" },
        ) {
            let response = try await synchronizedState().service.searchCatalog(
                query: query,
                songs: SearchPageWindow(count: songs.limit, offset: songs.offset),
                albums: SearchPageWindow(count: albums.limit, offset: albums.offset),
                artists: SearchPageWindow(count: artists.limit, offset: artists.offset),
            )
            return ServerSearchResults(
                songs: response.results.songs?.data ?? [],
                albums: response.results.albums?.data ?? [],
                artists: response.results.artists?.data ?? [],
            )
        }
    }

    /// Pass `bypassCache` to refresh past this session's cached answer; a
    /// request already in flight is still shared.
    nonisolated func album(id: String, bypassCache: Bool = false) async throws -> CatalogAlbum? {
        try await performLogged(
            "album",
            details: "id=\(id) bypassCache=\(bypassCache)",
            errorDetails: "id=\(id)",
            success: { "id=\(id) found=\($0 != nil)" },
        ) {
            try await synchronizedState().service.album(id: id, bypassCache: bypassCache).firstAlbum
        }
    }

    nonisolated func song(id: String, bypassCache: Bool = false) async throws -> CatalogSong? {
        try await performLogged(
            "song",
            details: "id=\(id) bypassCache=\(bypassCache)",
            errorDetails: "id=\(id)",
            success: { "id=\(id) found=\($0 != nil)" },
        ) {
            try await synchronizedState().service.song(id: id, bypassCache: bypassCache).firstSong
        }
    }

    /// `getArtist`: the artist with its albums in `relationships.albums`.
    nonisolated func artist(id: String, bypassCache: Bool = false) async throws -> CatalogArtist? {
        try await performLogged(
            "artist",
            details: "id=\(id) bypassCache=\(bypassCache)",
            errorDetails: "id=\(id)",
            success: { "id=\(id) found=\($0 != nil) albums=\($0?.relationships?.albums?.data.count ?? 0)" },
        ) {
            try await synchronizedState().service.artist(id: id, bypassCache: bypassCache).firstArtist
        }
    }

    /// The cover for a stored cover art ID, signed for this session. Build
    /// it when it is shown; never store it (it carries the user name and a
    /// token). Nil while no server is configured.
    nonisolated func artworkURL(coverArtID: String, width: Int, height: Int) -> URL? {
        guard hasConfiguredServer, !coverArtID.isEmpty else {
            return nil
        }
        let state = synchronizedState()
        return Self.resolveMediaURL(
            state.service.artworkURL(coverArtID: coverArtID),
            width: width,
            height: height,
            baseURL: state.baseURL,
        )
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

    nonisolated func synchronizedConfiguration() -> SubsonicConfiguration {
        stateLock.withLock {
            refreshConfigurationIfNeededLocked()
            return configuration
        }
    }

    nonisolated func synchronizedState() -> (baseURL: URL, service: SubsonicMusicService) {
        stateLock.withLock {
            refreshConfigurationIfNeededLocked()
            return (configuration.baseURL, service)
        }
    }

    nonisolated func refreshConfigurationIfNeededLocked() {
        guard pinnedConfiguration == nil else {
            return
        }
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
