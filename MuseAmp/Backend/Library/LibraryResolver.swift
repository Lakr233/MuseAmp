//
//  LibraryResolver.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// What album pages read from: the library, then the catalog cache, then
/// the server (DATA 11.2). Every album entry point goes through it, so an
/// album known on the device opens without a network.
///
/// - The first snapshot comes from the library, stored data and the
///   opener's hints, with or without a network.
/// - A refresh that fails changes nothing that is shown or stored; only the
///   reported availability changes.
/// - A snapshot never has fewer library rows than the library.
/// - Concurrent refreshes of one album share one request, and each answer
///   is recorded into the catalog cache once.
nonisolated protocol AlbumUpdatesProviding: AnyObject, Sendable {
    func albumUpdates(for reference: AlbumReference, refresh: CatalogRefreshPolicy) -> AsyncStream<ResolvedAlbum>
    func storedAlbum(for reference: AlbumReference) async -> ResolvedAlbum
}

actor LibraryResolver: AlbumUpdatesProviding {
    /// What one server request gave.
    nonisolated enum ServerFetch<Value: Sendable>: Sendable {
        case answer(Value)
        /// Subsonic error 70.
        case notFound
        case failed(CatalogAnswerFailure)
    }

    nonisolated struct RequestKey: Hashable {
        let server: CatalogServerKey
        let id: String
    }

    /// Where an album's data stands before merging.
    private nonisolated struct AlbumLocation {
        var albumID: String?
        var library: LocalAlbumSnapshot?
        var stored: StoredAlbumSnapshot?
        var answer: ServerAlbumSnapshot?
    }

    private nonisolated enum RefreshDecision {
        case skip(CatalogRefreshOutcome)
        case fetch
    }

    /// Session answers kept in memory, so a page rebuilt after a library
    /// change keeps the server's rows even when the cache could not store
    /// them.
    static let rememberedAnswerLimit = 64
    /// Song lookups run at most this many at a time (playlist refresh).
    private static let songRefreshConcurrency = 6

    let database: DatabaseManager
    let catalog: CatalogMetadataCache
    let apiClient: APIClient
    let availability: ServerAvailabilityMonitor
    let now: @Sendable () -> Date

    private var albumRequests: [RequestKey: Task<ServerFetch<ServerAlbumSnapshot>, Never>] = [:]
    private var songRequests: [RequestKey: Task<ServerFetch<CatalogSong>, Never>] = [:]
    private var answers: [RequestKey: ServerAlbumSnapshot] = [:]
    private var answerOrder: [RequestKey] = []
    private var answeredAt: [RequestKey: Date] = [:]
    /// The last library read per album, used only when a read fails, so a
    /// failed read never drops rows the page shows.
    private var lastLibrary: [String: LocalAlbumSnapshot] = [:]
    private var lastLibraryOrder: [String] = []

    /// Artists (LibraryResolver+Artists.swift)
    var artistRequests: [RequestKey: Task<ServerFetch<CatalogArtist>, Never>] = [:]
    /// Session answers per artist ID, so a page keeps the server's albums
    /// even when the cache could not store them.
    var artistAnswers: [RequestKey: ArtistServerEntry] = [:]
    var artistAnswerOrder: [RequestKey] = []
    /// Name lookups per identity key: when they ran and the IDs they found.
    var artistLookups: [RequestKey: (date: Date, artistIDs: [String])] = [:]
    /// The last library read per artist key, used only when a read fails.
    var lastArtistLibrary: [String: LibraryArtistPage] = [:]

    init(
        database: DatabaseManager,
        catalog: CatalogMetadataCache,
        apiClient: APIClient,
        availability: ServerAvailabilityMonitor,
        now: @escaping @Sendable () -> Date = { Date() },
    ) {
        self.database = database
        self.catalog = catalog
        self.apiClient = apiClient
        self.availability = availability
        self.now = now
    }

    // MARK: - Albums

    /// Yields complete snapshots: the first from the library, stored data
    /// and hints within one background read; a second when the server step
    /// ends, with `refresh` set. The stream then finishes. With nothing to
    /// ask, the only snapshot already carries its `refresh` outcome.
    nonisolated func albumUpdates(
        for reference: AlbumReference,
        refresh: CatalogRefreshPolicy = .ifStale,
    ) -> AsyncStream<ResolvedAlbum> {
        AsyncStream { continuation in
            let task = Task {
                await self.produceAlbumUpdates(for: reference, policy: refresh) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Library, stored data, this session's answers and hints. Never asks
    /// the server (library changes, menus).
    func storedAlbum(for reference: AlbumReference) async -> ResolvedAlbum {
        let server = apiClient.catalogServerKey
        let location = await locate(reference, server: server)
        let currentAvailability = await availability.availability
        return merge(reference, location, availability: currentAvailability, refresh: .skipped)
    }

    private func produceAlbumUpdates(
        for reference: AlbumReference,
        policy: CatalogRefreshPolicy,
        yield: @Sendable (ResolvedAlbum) -> Void,
    ) async {
        let server = apiClient.catalogServerKey
        let location = await locate(reference, server: server)
        let currentAvailability = await availability.availability

        switch decide(policy, reference: reference, location: location, server: server, availability: currentAvailability) {
        case let .skip(outcome):
            yield(merge(reference, location, availability: currentAvailability, refresh: outcome))
            return
        case .fetch:
            break
        }
        let first = merge(reference, location, availability: currentAvailability, refresh: nil)
        yield(first)
        guard let server, !Task.isCancelled else {
            return
        }

        let (refreshed, outcome) = await refreshFromServer(reference, location: location, server: server)
        let afterAvailability = await availability.availability
        var final = merge(reference, refreshed, availability: afterAvailability, refresh: outcome)
        switch outcome {
        case let .failed(failedAvailability):
            final.availability = failedAvailability
        case .updated, .unchanged:
            final.refresh = Self.sameContent(first, final) ? .unchanged : .updated
        case .notFound, .skipped:
            break
        }
        yield(final)
    }

    private func decide(
        _ policy: CatalogRefreshPolicy,
        reference: AlbumReference,
        location: AlbumLocation,
        server: CatalogServerKey?,
        availability: CatalogAvailability,
    ) -> RefreshDecision {
        if policy == .never || reference.isLocalOnly {
            return .skip(.skipped)
        }
        if let albumID = location.albumID, !albumID.isKnownAlbumID {
            return .skip(.skipped)
        }
        if location.albumID == nil, reference.songID == nil {
            return .skip(.skipped)
        }
        guard let server else {
            return .skip(.failed(.notConfigured))
        }
        if availability == .offline {
            return .skip(.failed(.offline))
        }
        if policy == .always {
            return .fetch
        }
        guard let albumID = location.albumID else {
            return .fetch
        }
        if let answered = answeredAt[RequestKey(server: server, id: albumID)],
           now().timeIntervalSince(answered) < CatalogCachePolicy.minimumRefreshInterval
        {
            return .skip(.skipped)
        }
        if let stored = location.stored, !stored.album.isStale(now: now()) {
            return .skip(.skipped)
        }
        return .fetch
    }

    /// Asks the server for the song's album (when only the song is known),
    /// then for the album, and reads the library and the cache again.
    private func refreshFromServer(
        _ reference: AlbumReference,
        location: AlbumLocation,
        server: CatalogServerKey,
    ) async -> (AlbumLocation, CatalogRefreshOutcome) {
        var albumID = location.albumID
        if albumID == nil, let songID = reference.songID {
            switch await fetchSong(songID, server: server) {
            case let .answer(song):
                albumID = song.relationships?.albums?.data.first?.id.nilIfEmpty
            case .notFound:
                return (location, .notFound)
            case let .failed(failure):
                return await (location, .failed(availability(after: failure)))
            }
        }
        guard let albumID else {
            // The server knows the song but names no album.
            return (location, .unchanged)
        }
        let fetch = await fetchAlbum(albumID, server: server)
        var refreshed = await locate(reference, server: server, albumID: albumID)
        switch fetch {
        case let .answer(snapshot):
            refreshed.answer = snapshot
            return (refreshed, .updated)
        case .notFound:
            refreshed.answer = .notFound
            return (refreshed, .notFound)
        case let .failed(failure):
            return await (refreshed, .failed(availability(after: failure)))
        }
    }

    /// The availability a failed request leaves the page in.
    func availability(after failure: CatalogAnswerFailure) async -> CatalogAvailability {
        let current = await availability.availability
        switch failure {
        case .transport, .server, .invalidAnswer:
            return current == .offline ? .offline : .unreachable
        case .cancelled:
            return current
        }
    }

    // MARK: - Reading

    private func locate(
        _ reference: AlbumReference,
        server: CatalogServerKey?,
        albumID knownAlbumID: String? = nil,
    ) async -> AlbumLocation {
        var albumID = knownAlbumID
        if albumID == nil, let songID = reference.songID,
           let libraryAlbumID = await libraryAlbumID(ofTrack: songID)?.nilIfEmpty,
           libraryAlbumID.isKnownAlbumID || reference.albumID == nil
        {
            // Opened from a song the library has: the library's album wins,
            // unless it is the "unknown" album and the opener knows better.
            albumID = libraryAlbumID
        }
        if albumID == nil {
            albumID = reference.albumID
        }
        if albumID == nil, let songID = reference.songID, let server {
            albumID = await catalog.song(id: songID, server: server)?.record.albumID?.nilIfEmpty
        }
        guard let albumID else {
            return AlbumLocation()
        }
        let library = await readLibrary(albumID: albumID)
        guard albumID.isKnownAlbumID, let server else {
            return AlbumLocation(albumID: albumID, library: library)
        }
        let stored = await catalog.storedAlbum(id: albumID, server: server).map(StoredAlbumSnapshot.init)
        return AlbumLocation(
            albumID: albumID,
            library: library,
            stored: stored,
            answer: answers[RequestKey(server: server, id: albumID)],
        )
    }

    private func libraryAlbumID(ofTrack trackID: String) async -> String? {
        do {
            return try await database.read { try $0.track(trackID: trackID)?.albumID }
        } catch {
            AppLog.error(self, "libraryAlbumID read failed trackID=\(trackID) error=\(error)")
            return nil
        }
    }

    private func readLibrary(albumID: String) async -> LocalAlbumSnapshot? {
        do {
            let snapshot = try await database.read { database -> LocalAlbumSnapshot? in
                let tracks = try database.tracks(inAlbumID: albumID)
                guard !tracks.isEmpty else {
                    return nil
                }
                let ordered = tracks.sortedInAlbumOrder()
                return try LocalAlbumSnapshot(
                    album: database.album(albumID: albumID),
                    tracks: ordered,
                    downloadedIDs: database.downloadedTrackIDs(among: ordered.map(\.trackID)),
                )
            }
            rememberLibrary(snapshot, albumID: albumID)
            return snapshot
        } catch {
            AppLog.error(self, "readLibrary failed albumID=\(albumID) error=\(error)")
            return lastLibrary[albumID]
        }
    }

    private func merge(
        _ reference: AlbumReference,
        _ location: AlbumLocation,
        availability: CatalogAvailability,
        refresh: CatalogRefreshOutcome?,
    ) -> ResolvedAlbum {
        AlbumMerge.resolve(
            reference: reference,
            albumID: location.albumID,
            library: location.library,
            stored: location.stored,
            server: location.answer,
            availability: availability,
            refresh: refresh,
        )
    }

    /// Equal for the page: everything but the refresh outcome and the
    /// availability.
    private static func sameContent(_ lhs: ResolvedAlbum, _ rhs: ResolvedAlbum) -> Bool {
        var left = lhs
        left.refresh = rhs.refresh
        left.availability = rhs.availability
        left.sources = rhs.sources
        return left == rhs
    }

    // MARK: - Server requests (shared per item)

    private func fetchAlbum(_ albumID: String, server: CatalogServerKey) async -> ServerFetch<ServerAlbumSnapshot> {
        let key = RequestKey(server: server, id: albumID)
        if let running = albumRequests[key] {
            return await running.value
        }
        let task = Task { [apiClient, catalog, availability] () -> ServerFetch<ServerAlbumSnapshot> in
            let requestedAt = Date()
            let result: Result<CatalogAlbum?, Error>
            do {
                result = try await .success(apiClient.album(id: albumID, bypassCache: true))
            } catch {
                result = .failure(error)
            }
            // The account changed while the request ran: the answer belongs
            // to neither key, so it is dropped.
            guard apiClient.catalogServerKey == server else {
                return .failed(.cancelled)
            }
            let outcome = await CatalogAnswerRecorder.recordAlbum(
                result,
                albumID: albumID,
                server: server,
                requestedAt: requestedAt,
                in: catalog,
            )
            switch outcome {
            case .notFound:
                await availability.reportAnswer()
                return .notFound
            case .stored:
                await availability.reportAnswer()
                guard case let .success(album?) = result else {
                    return .failed(.invalidAnswer)
                }
                return .answer(.answer(album, ServerAlbumSnapshot.completeness(of: album)))
            case let .failed(failure):
                await availability.reportFailure(failure)
                return .failed(failure)
            }
        }
        albumRequests[key] = task
        let value = await task.value
        if albumRequests[key] == task {
            albumRequests[key] = nil
        }
        switch value {
        case let .answer(snapshot):
            remember(snapshot, for: key)
        case .notFound:
            remember(.notFound, for: key)
        case .failed:
            break
        }
        return value
    }

    private func fetchSong(_ songID: String, server: CatalogServerKey) async -> ServerFetch<CatalogSong> {
        let key = RequestKey(server: server, id: songID)
        if let running = songRequests[key] {
            return await running.value
        }
        let task = Task { [apiClient, catalog, availability] () -> ServerFetch<CatalogSong> in
            let requestedAt = Date()
            let result: Result<CatalogSong?, Error>
            do {
                result = try await .success(apiClient.song(id: songID, bypassCache: true))
            } catch {
                result = .failure(error)
            }
            guard apiClient.catalogServerKey == server else {
                return .failed(.cancelled)
            }
            let outcome = await CatalogAnswerRecorder.recordSong(
                result,
                songID: songID,
                server: server,
                requestedAt: requestedAt,
                in: catalog,
            )
            switch outcome {
            case .notFound:
                await availability.reportAnswer()
                return .notFound
            case .stored:
                await availability.reportAnswer()
                guard case let .success(song?) = result else {
                    return .failed(.invalidAnswer)
                }
                return .answer(song)
            case let .failed(failure):
                await availability.reportFailure(failure)
                return .failed(failure)
            }
        }
        songRequests[key] = task
        let value = await task.value
        if songRequests[key] == task {
            songRequests[key] = nil
        }
        return value
    }

    private func remember(_ answer: ServerAlbumSnapshot, for key: RequestKey) {
        answeredAt[key] = now()
        if answers.updateValue(answer, forKey: key) == nil {
            answerOrder.append(key)
        }
        while answerOrder.count > Self.rememberedAnswerLimit {
            let evicted = answerOrder.removeFirst()
            answers[evicted] = nil
            answeredAt[evicted] = nil
        }
    }

    private func rememberLibrary(_ snapshot: LocalAlbumSnapshot?, albumID: String) {
        guard let snapshot else {
            lastLibrary[albumID] = nil
            lastLibraryOrder.removeAll { $0 == albumID }
            return
        }
        if lastLibrary.updateValue(snapshot, forKey: albumID) == nil {
            lastLibraryOrder.append(albumID)
        }
        while lastLibraryOrder.count > Self.rememberedAnswerLimit {
            lastLibrary[lastLibraryOrder.removeFirst()] = nil
        }
    }

    // MARK: - Other callers

    /// Fresh server songs for a playlist refresh, keyed by ID. Each answer is
    /// recorded into the catalog cache; songs without an answer are absent.
    func refreshSongs(ids: [String]) async -> [String: CatalogSong] {
        guard let server = apiClient.catalogServerKey else {
            return [:]
        }
        var seen: Set<String> = []
        let unique = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        var results: [String: CatalogSong] = [:]
        await withTaskGroup(of: (String, CatalogSong?).self) { group in
            var pending = unique.makeIterator()
            func addNext() {
                guard let id = pending.next() else {
                    return
                }
                group.addTask {
                    guard case let .answer(song) = await self.fetchSong(id, server: server) else {
                        return (id, nil)
                    }
                    return (id, song)
                }
            }
            for _ in 0 ..< Self.songRefreshConcurrency {
                addNext()
            }
            while let (id, song) = await group.next() {
                if let song {
                    results[id] = song
                }
                addNext()
            }
        }
        return results
    }

    /// Drops this session's answers for a server (sign-out), as the catalog
    /// cache drops its rows.
    func forget(server: CatalogServerKey) {
        let removed = answers.keys.filter { $0.server == server }
        for key in removed {
            answers[key] = nil
            answeredAt[key] = nil
        }
        answerOrder.removeAll { $0.server == server }
        forgetArtists(server: server)
    }
}
