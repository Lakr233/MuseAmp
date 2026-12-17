//
//  SubsonicMusicService.swift
//  SubsonicClientKit
//
//  Created by @Lakr233 on 2026/04/14.
//

import Foundation

public final class SubsonicMusicService: Sendable {
    public let baseURL: URL

    private let username: String
    private let password: String
    private let session: URLSession
    private let authLock = NSLock()
    private let tokenSalt = UUID().uuidString.replacingOccurrences(of: "-", with: "")

    private nonisolated(unsafe) var authMode: SubsonicAuthenticationMode = .token

    private let searchCache = ResponseCache<SearchResponse>()
    private let songCache = ResponseCache<SongResponse>()
    private let albumCache = ResponseCache<AlbumResponse>()
    private let artistCache = ResponseCache<ArtistResponse>()
    private let playbackCache = ResponseCache<PlaybackInfo>()
    private let lyricsCache = ResponseCache<LyricsResponse>()
    private let coalescer = RequestCoalescer()
    private let decoder = JSONDecoder()

    public init(
        baseURL: URL,
        username: String,
        password: String,
        session: URLSession = .shared,
    ) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.session = session
    }

    public func ping() async throws {
        _ = try await perform(.ping, cache: nil) { (payload: SubsonicPingPayload) in
            payload
        }
    }

    public func search(
        query: String,
        type: SearchType,
        limit: Int = 20,
        offset: Int = 0,
        cacheSearchResponses: Bool = true,
    ) async throws -> SearchResponse {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedQuery.isEmpty == false else {
            throw APIError.invalidRequest
        }

        let cache = cacheSearchResponses ? searchCache : nil
        return try await perform(
            .search(query: trimmedQuery, type: type, limit: limit, offset: offset),
            cache: cache,
        ) { (payload: SubsonicSearchResultPayload) in
            Self.mapSearchResponse(
                payload.searchResult,
                type: type,
                limit: limit,
                offset: offset,
                artworkBuilder: self.artworkTemplateURL,
            )
        }
    }

    /// Songs, albums and artists in one `search3` request. Every list in the
    /// answer is present (possibly empty); a list is "more may follow" when
    /// it filled its window. Answers are never cached: search results go
    /// stale, and the app keeps the metadata it needs itself.
    public func searchCatalog(
        query: String,
        songs: SearchPageWindow,
        albums: SearchPageWindow,
        artists: SearchPageWindow,
    ) async throws -> SearchResponse {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedQuery.isEmpty == false else {
            throw APIError.invalidRequest
        }
        let endpoint = SubsonicEndpoint.searchCatalog(query: trimmedQuery, songs: songs, albums: albums, artists: artists)
        return try await perform(endpoint, cache: nil) { (payload: SubsonicSearchResultPayload) in
            Self.mapCatalogSearchResponse(
                payload.searchResult,
                songs: songs,
                albums: albums,
                artists: artists,
                artworkBuilder: self.artworkTemplateURL,
            )
        }
    }

    /// `bypassCache` sends a new request even when a response is cached
    /// (a refresh), but still shares a request already in flight. The new
    /// response replaces the cached one; a failure leaves it in place.
    public func album(id: String, bypassCache: Bool = false) async throws -> AlbumResponse {
        try await perform(.album(id: id), cache: albumCache, bypassCache: bypassCache) { (payload: SubsonicAlbumPayload) in
            guard let album = payload.album else {
                return AlbumResponse(href: nil, next: nil, data: [])
            }
            return AlbumResponse(href: nil, next: nil, data: [Self.mapAlbum(album, artworkBuilder: self.artworkTemplateURL)])
        }
    }

    /// See `album(id:bypassCache:)`.
    public func song(id: String, bypassCache: Bool = false) async throws -> SongResponse {
        try await perform(.song(id: id), cache: songCache, bypassCache: bypassCache) { (payload: SubsonicSongPayload) in
            guard let song = payload.song else {
                return SongResponse(href: nil, next: nil, data: [])
            }
            let mapped = Self.mapSong(
                song,
                coverArtID: song.coverArt,
                artworkBuilder: self.artworkTemplateURL,
            )
            return SongResponse(href: nil, next: nil, data: [mapped])
        }
    }

    /// `getArtist`: the artist with its albums in
    /// `relationships.albums`. See `album(id:bypassCache:)` for the cache.
    public func artist(id: String, bypassCache: Bool = false) async throws -> ArtistResponse {
        try await perform(.artist(id: id), cache: artistCache, bypassCache: bypassCache) { (payload: SubsonicArtistPayload) in
            guard let artist = payload.artist else {
                return ArtistResponse(href: nil, next: nil, data: [])
            }
            return ArtistResponse(href: nil, next: nil, data: [Self.mapArtist(artist, artworkBuilder: self.artworkTemplateURL)])
        }
    }

    /// The cover URL for a cover art ID, signed for the current session.
    /// It carries the user name and a token: build it when it is shown and
    /// never store it.
    public func artworkURL(coverArtID: String) -> String? {
        artworkTemplateURL(coverArtID: coverArtID)
    }

    public func playback(id: String) async throws -> PlaybackInfo {
        let cacheKey = responseCacheKey(for: .stream(id: id))
        if let fresh = await playbackCache.freshValue(forKey: cacheKey, ttl: .infinity) {
            return fresh
        }

        guard let rawSong = try await fetchSubsonicSong(id: id) else {
            throw APIError.invalidResponse
        }
        let song = Self.mapSong(rawSong, coverArtID: nil, artworkBuilder: { _ in nil })

        let info = try PlaybackInfo(
            playbackURL: endpointURL(for: .stream(id: id), authMode: currentAuthMode()).absoluteString,
            size: rawSong.size ?? 0,
            title: song.attributes.name,
            artist: song.attributes.artistName,
            artistID: song.relationships?.artists?.data.first?.id ?? "",
            album: song.attributes.albumName ?? "",
            albumID: song.relationships?.albums?.data.first?.id ?? "",
            codec: rawSong.contentType ?? rawSong.suffix ?? "unknown",
        )
        await playbackCache.setValue(info, forKey: cacheKey)
        return info
    }

    /// `bypassCache` sends a new request even when a response is cached,
    /// and does not fall back to the cached response if that request fails.
    /// The new response replaces the cached one.
    public func lyrics(id: String, bypassCache: Bool = false) async throws -> LyricsResponse {
        try await perform(.lyrics(id: id), cache: lyricsCache, bypassCache: bypassCache) { (payload: SubsonicLyricsPayload) in
            LyricsResponse(lyrics: payload.text)
        }
    }

    private func perform<Response: Decodable, Output: Sendable>(
        _ endpoint: SubsonicEndpoint,
        cache: ResponseCache<Output>? = nil,
        bypassCache: Bool = false,
        decode: @escaping @Sendable (Response) async throws -> Output,
    ) async throws -> Output {
        guard baseURL.host != "example.com" else {
            throw APIError.transportFailed(
                message: String(localized: "No server configured.", bundle: .module),
            )
        }

        let cacheKey = responseCacheKey(for: endpoint)

        if !bypassCache, let cache, let fresh = await cache.freshValue(forKey: cacheKey, ttl: .infinity) {
            return fresh
        }

        let initialAuthMode = currentAuthMode()
        var rawData = try await fetchNetworkData(
            for: endpoint,
            authMode: initialAuthMode,
            coalescingKey: cache == nil ? nil : cacheKey,
        )

        let decodedPayload: Response
        do {
            decodedPayload = try decodeSubsonicResponse(Response.self, from: rawData)
        } catch {
            guard initialAuthMode == .token, shouldFallbackToPlainAuth(for: error) else {
                throw error
            }

            updateAuthMode(.plain)
            rawData = try await fetchNetworkData(
                for: endpoint,
                authMode: .plain,
                coalescingKey: nil,
            )
            decodedPayload = try decodeSubsonicResponse(Response.self, from: rawData)
        }
        let mapped = try await decode(decodedPayload)
        if let cache {
            await cache.setValue(mapped, forKey: cacheKey)
        }
        return mapped
    }

    private func fetchNetworkData(
        for endpoint: SubsonicEndpoint,
        authMode: SubsonicAuthenticationMode,
        coalescingKey: String?,
    ) async throws -> Data {
        let work: @Sendable () async throws -> Data = { [self] in
            let request = try URLRequest(url: endpointURL(for: endpoint, authMode: authMode))
            return try await Self.fetchRawData(session: session, request: request)
        }

        if let coalescingKey {
            return try await coalescer.perform(forKey: coalescingKey, work: work)
        } else {
            return try await work()
        }
    }

    private func decodeSubsonicResponse<Response: Decodable>(_ type: Response.Type, from data: Data) throws -> Response {
        let wrapped: SubsonicResponse<Response>
        do {
            wrapped = try decoder.decode(SubsonicResponse<Response>.self, from: data)
        } catch {
            let context = decodeContext(for: error)
            let host = baseURL.host ?? String(localized: "server", bundle: .module)
            let message = String(
                format: String(localized: "Failed to decode %@ from %@: %@", bundle: .module),
                locale: .current,
                String(describing: type),
                host,
                context,
            )
            throw APIError.decodingFailed(message: message)
        }

        if wrapped.status == "ok", let payload = wrapped.payload {
            return payload
        }

        let error = wrapped.error
        throw APIError.subsonicRequestFailed(
            code: error?.code,
            message: error?.message ?? String(localized: "Unknown Subsonic error.", bundle: .module),
        )
    }

    private func responseCacheKey(for endpoint: SubsonicEndpoint) -> String {
        "\(baseURL.absoluteString)|\(username)|\(endpoint.cacheIdentifier)"
    }

    private func endpointURL(for endpoint: SubsonicEndpoint, authMode: SubsonicAuthenticationMode) throws -> URL {
        try endpoint.url(baseURL: baseURL, authorization: authorization(mode: authMode))
    }

    private func fetchSubsonicSong(id: String) async throws -> SubsonicSong? {
        try await perform(.song(id: id), cache: nil) { (payload: SubsonicSongPayload) in
            payload.song
        }
    }

    private func authorization(mode: SubsonicAuthenticationMode) -> SubsonicAuthorization {
        SubsonicAuthorization(
            username: username,
            password: password,
            mode: mode,
            tokenSalt: tokenSalt,
        )
    }

    private func artworkTemplateURL(coverArtID: String?) -> String? {
        guard let coverArtID, coverArtID.isEmpty == false else {
            return nil
        }

        guard let url = try? endpointURL(for: .coverArt(id: coverArtID), authMode: currentAuthMode()) else {
            return nil
        }
        return url.absoluteString
    }

    private func currentAuthMode() -> SubsonicAuthenticationMode {
        authLock.withLock { authMode }
    }

    private func updateAuthMode(_ mode: SubsonicAuthenticationMode) {
        authLock.withLock {
            authMode = mode
        }
    }

    private func shouldFallbackToPlainAuth(for error: Error) -> Bool {
        switch error {
        case let APIError.subsonicRequestFailed(code, message):
            let text = message.lowercased()
            return code == 40
                || code == 41
                || text.contains("token")
                || text.contains("salt")
                || text.contains("password")
                || text.contains("authentication")
                || text.contains("credential")
        case let APIError.requestFailed(statusCode, _):
            return statusCode == 401 || statusCode == 403
        default:
            return false
        }
    }

    private static func fetchRawData(session: URLSession, request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse

        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            let host = request.url?.host ?? String(localized: "server", bundle: .module)
            throw APIError.transportFailed(
                message: String(
                    format: String(localized: "Request to %@ failed: %@", bundle: .module),
                    locale: .current,
                    host,
                    error.localizedDescription,
                ),
            )
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        guard (200 ... 299).contains(httpResponse.statusCode) else {
            let serverMessage: String? = {
                guard
                    let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                    let message = json["error"] as? String
                else {
                    return nil
                }
                return message
            }()
            throw APIError.requestFailed(
                statusCode: httpResponse.statusCode,
                serverMessage: serverMessage,
            )
        }

        return data
    }

    private func decodeContext(for error: Error) -> String {
        switch error {
        case let DecodingError.keyNotFound(key, context):
            String(format: String(localized: "missing key '%@' at %@", bundle: .module), locale: .current, key.stringValue, codingPath(from: context.codingPath))
        case let DecodingError.typeMismatch(type, context):
            String(format: String(localized: "type mismatch for %@ at %@", bundle: .module), locale: .current, String(describing: type), codingPath(from: context.codingPath))
        case let DecodingError.valueNotFound(type, context):
            String(format: String(localized: "missing value for %@ at %@", bundle: .module), locale: .current, String(describing: type), codingPath(from: context.codingPath))
        case let DecodingError.dataCorrupted(context):
            String(format: String(localized: "data corrupted at %@: %@", bundle: .module), locale: .current, codingPath(from: context.codingPath), context.debugDescription)
        default:
            error.localizedDescription
        }
    }

    private func codingPath(from codingPath: [CodingKey]) -> String {
        guard codingPath.isEmpty == false else {
            return String(localized: "<root>", bundle: .module)
        }
        return codingPath.map(\.stringValue).joined(separator: ".")
    }
}

private extension SubsonicMusicService {
    typealias ArtworkBuilder = (_ coverArtID: String?) -> String?

    static func mapSearchResponse(
        _ result: SubsonicSearchResult?,
        type: SearchType,
        limit: Int,
        offset: Int,
        artworkBuilder: ArtworkBuilder,
    ) -> SearchResponse {
        let result = result ?? SubsonicSearchResult(songs: [], albums: [], artists: [])
        let nextOffset = offset + limit

        func mapList<Raw, Mapped: Sendable>(
            _ items: [Raw],
            target: SearchType,
            transform: (Raw) -> Mapped,
        ) -> ResourceList<Mapped>? {
            guard type == target || !items.isEmpty else {
                return nil
            }
            return ResourceList(
                href: nil,
                next: items.count >= limit ? "offset:\(nextOffset)" : nil,
                data: items.map(transform),
            )
        }

        return SearchResponse(
            results: SearchResults(
                songs: mapList(result.songs, target: .song) {
                    mapSong($0, coverArtID: $0.coverArt, artworkBuilder: artworkBuilder)
                },
                albums: mapList(result.albums, target: .album) { mapAlbum($0, artworkBuilder: artworkBuilder) },
                artists: mapList(result.artists, target: .artist) { mapArtist($0, artworkBuilder: artworkBuilder) },
            ),
        )
    }

    static func mapCatalogSearchResponse(
        _ result: SubsonicSearchResult?,
        songs: SearchPageWindow,
        albums: SearchPageWindow,
        artists: SearchPageWindow,
        artworkBuilder: ArtworkBuilder,
    ) -> SearchResponse {
        let result = result ?? SubsonicSearchResult(songs: [], albums: [], artists: [])

        func mapList<Raw, Mapped: Sendable>(
            _ items: [Raw],
            window: SearchPageWindow,
            transform: (Raw) -> Mapped,
        ) -> ResourceList<Mapped> {
            let isFull = window.count > 0 && items.count >= window.count
            return ResourceList(
                href: nil,
                next: isFull ? "offset:\(window.offset + items.count)" : nil,
                data: items.map(transform),
            )
        }

        return SearchResponse(
            results: SearchResults(
                songs: mapList(result.songs, window: songs) {
                    mapSong($0, coverArtID: $0.coverArt, artworkBuilder: artworkBuilder)
                },
                albums: mapList(result.albums, window: albums) { mapAlbum($0, artworkBuilder: artworkBuilder) },
                artists: mapList(result.artists, window: artists) { mapArtist($0, artworkBuilder: artworkBuilder) },
            ),
        )
    }

    static func artwork(coverArtID: String?, artworkBuilder: ArtworkBuilder) -> Artwork {
        let coverArtID = coverArtID.flatMap { $0.isEmpty ? nil : $0 }
        return Artwork(width: nil, height: nil, url: artworkBuilder(coverArtID), coverArtID: coverArtID)
    }

    /// `coverArtID` is the cover the song is shown with: its own, or the
    /// album's when it comes inside an album answer (as before).
    static func mapSong(_ song: SubsonicSong, coverArtID: String?, artworkBuilder: ArtworkBuilder) -> CatalogSong {
        let artwork = artwork(coverArtID: coverArtID, artworkBuilder: artworkBuilder)
        let artists = artistList(
            references: song.artists,
            fallbackID: song.artistId,
            fallbackName: song.artist,
            artworkURL: artwork.url,
        )
        let albumArtists = song.albumArtists.isEmpty
            ? nil
            : artistList(references: song.albumArtists, fallbackID: nil, fallbackName: nil, artworkURL: nil)
        let album = mapAlbumPlaceholder(
            id: song.albumId,
            name: song.album,
            artistName: song.artist,
            artwork: artwork,
        )
        let genres = song.genres.isEmpty ? song.genre.map { [$0] } : song.genres

        return CatalogSong(
            id: song.id,
            type: "songs",
            href: nil,
            attributes: CatalogSongAttributes(
                name: song.title,
                artistName: song.artist ?? "",
                albumName: song.album,
                durationInMillis: song.duration.map { $0 * 1000 },
                trackNumber: song.track,
                discNumber: song.discNumber,
                releaseDate: song.year.map(String.init),
                composerName: nil,
                hasLyrics: true,
                artwork: artwork,
                genreNames: genres,
            ),
            relationships: CatalogSongRelationships(
                artists: artists,
                albums: album.map { ResourceList(href: nil, next: nil, data: [$0]) },
                albumArtists: albumArtists,
            ),
        )
    }

    static func mapAlbum(_ album: SubsonicAlbum, artworkBuilder: ArtworkBuilder) -> CatalogAlbum {
        let artwork = artwork(coverArtID: album.coverArt, artworkBuilder: artworkBuilder)
        let artists = artistList(
            references: album.artists,
            fallbackID: album.artistId,
            fallbackName: album.artist,
            artworkURL: artwork.url,
        )
        // Songs inside an album are shown with the album's cover (as before).
        let tracks = album.songs.map { mapSong($0, coverArtID: album.coverArt, artworkBuilder: artworkBuilder) }
        let genres = album.genres.isEmpty ? album.genre.map { [$0] } : album.genres

        return CatalogAlbum(
            id: album.id,
            type: "albums",
            href: nil,
            attributes: CatalogAlbumAttributes(
                artistName: album.artist ?? "",
                name: album.name,
                trackCount: album.songCount ?? tracks.count,
                releaseDate: album.year.map(String.init),
                genreNames: genres,
                artwork: artwork,
                sortName: album.sortName,
            ),
            relationships: CatalogAlbumRelationships(
                artists: artists,
                tracks: tracks.isEmpty ? nil : ResourceList(href: nil, next: nil, data: tracks),
            ),
        )
    }

    static func mapArtist(_ artist: SubsonicArtist, artworkBuilder: ArtworkBuilder) -> CatalogArtist {
        let albums = artist.albums.map { mapAlbum($0, artworkBuilder: artworkBuilder) }
        return CatalogArtist(
            id: artist.id,
            type: "artists",
            href: nil,
            attributes: CatalogArtistAttributes(
                name: artist.name,
                artwork: artwork(coverArtID: artist.coverArt, artworkBuilder: artworkBuilder),
                albumCount: artist.albumCount,
                sortName: artist.sortName,
            ),
            relationships: albums.isEmpty ? nil : CatalogArtistRelationships(
                albums: ResourceList(href: nil, next: nil, data: albums),
            ),
        )
    }

    /// The OpenSubsonic list when the server sent one, else the single
    /// `artistId`/`artist` pair. Entries keep the artwork URL the old
    /// placeholder had, but never a cover ID: it is not the artist's own.
    static func artistList(
        references: [SubsonicArtistReference],
        fallbackID: String?,
        fallbackName: String?,
        artworkURL: String?,
    ) -> ResourceList<CatalogArtist>? {
        let artists: [CatalogArtist] = if references.isEmpty {
            mapArtistPlaceholder(id: fallbackID, name: fallbackName, artworkURL: artworkURL).map { [$0] } ?? []
        } else {
            references.map { reference in
                CatalogArtist(
                    id: reference.id ?? "",
                    attributes: CatalogArtistAttributes(
                        name: reference.name,
                        artwork: Artwork(width: nil, height: nil, url: artworkURL),
                    ),
                )
            }
        }
        return artists.isEmpty ? nil : ResourceList(href: nil, next: nil, data: artists)
    }

    static func mapArtistPlaceholder(id: String?, name: String?, artworkURL: String?) -> CatalogArtist? {
        guard let id, let name, !name.isEmpty else {
            return nil
        }
        return CatalogArtist(
            id: id,
            attributes: CatalogArtistAttributes(
                name: name,
                artwork: Artwork(width: nil, height: nil, url: artworkURL),
            ),
        )
    }

    static func mapAlbumPlaceholder(id: String?, name: String?, artistName: String?, artwork: Artwork) -> CatalogAlbum? {
        guard let id, let name, !name.isEmpty else {
            return nil
        }
        return CatalogAlbum(
            id: id,
            type: "albums",
            href: nil,
            attributes: CatalogAlbumAttributes(
                artistName: artistName ?? "",
                name: name,
                artwork: artwork,
            ),
            relationships: nil,
        )
    }
}

private struct SubsonicPingPayload: Decodable {}
