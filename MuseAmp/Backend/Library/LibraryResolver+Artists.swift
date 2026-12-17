//
//  LibraryResolver+Artists.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// What artist pages read from. The same rules as albums: the library and
/// stored server data first, with or without a network; the server behind
/// them; a failure changes only the reported availability.
nonisolated protocol ArtistUpdatesProviding: AnyObject, Sendable {
    func artistUpdates(for reference: ArtistReference, refresh: CatalogRefreshPolicy) -> AsyncStream<ResolvedArtist>
    func storedArtist(for reference: ArtistReference) async -> ResolvedArtist
}

extension LibraryResolver: ArtistUpdatesProviding {
    /// Songs the page lists before Show All.
    static let artistPageSongLimit = 8
    /// One name can have several IDs on a server; at most this many are
    /// asked about.
    static let artistServerIDLimit = 3
    private static let artistLookupLimit = 20
    private static let rememberedLookupLimit = 256

    /// Where an artist's data stands before merging.
    nonisolated struct ArtistLocation: Sendable {
        var library: LibraryArtistPage?
        /// Server IDs to ask about: the opener's, those stored under the
        /// artist's key, and those a name lookup of this session found.
        var artistIDs: [String] = []
        var entries: [ArtistServerEntry] = []
        var stubAlbums: [CatalogAlbumRecord] = []
    }

    private nonisolated enum ArtistRefreshDecision {
        case skip(CatalogRefreshOutcome)
        case fetch
    }

    /// Yields complete snapshots: the first from the library and stored
    /// data within one background read; a second when the server step ends,
    /// with `refresh` set. With nothing to ask, the only snapshot already
    /// carries its outcome.
    nonisolated func artistUpdates(
        for reference: ArtistReference,
        refresh: CatalogRefreshPolicy = .ifStale,
    ) -> AsyncStream<ResolvedArtist> {
        AsyncStream { continuation in
            let task = Task {
                await self.produceArtistUpdates(for: reference, policy: refresh) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Library, stored data and this session's answers. Never asks the
    /// server (library changes).
    func storedArtist(for reference: ArtistReference) async -> ResolvedArtist {
        let server = apiClient.catalogServerKey
        let location = await locateArtist(reference, server: server)
        let currentAvailability = await availability.availability
        return mergeArtist(reference, location, availability: currentAvailability, refresh: .skipped)
    }

    private func produceArtistUpdates(
        for reference: ArtistReference,
        policy: CatalogRefreshPolicy,
        yield: @Sendable (ResolvedArtist) -> Void,
    ) async {
        let server = apiClient.catalogServerKey
        let location = await locateArtist(reference, server: server)
        let currentAvailability = await availability.availability

        switch decideArtist(policy, reference: reference, location: location, server: server, availability: currentAvailability) {
        case let .skip(outcome):
            yield(mergeArtist(reference, location, availability: currentAvailability, refresh: outcome))
            return
        case .fetch:
            break
        }
        let first = mergeArtist(reference, location, availability: currentAvailability, refresh: nil)
        yield(first)
        guard let server, !Task.isCancelled else {
            return
        }

        let outcome = await refreshArtistFromServer(reference, location: location, server: server)
        let refreshed = await locateArtist(reference, server: server)
        let afterAvailability = await availability.availability
        var final = mergeArtist(reference, refreshed, availability: afterAvailability, refresh: outcome)
        switch outcome {
        case let .failed(failedAvailability):
            final.availability = failedAvailability
        case .updated, .unchanged:
            final.refresh = Self.sameArtistContent(first, final) ? .unchanged : .updated
        case .notFound, .skipped:
            break
        }
        yield(final)
    }

    private func decideArtist(
        _ policy: CatalogRefreshPolicy,
        reference: ArtistReference,
        location: ArtistLocation,
        server: CatalogServerKey?,
        availability: CatalogAvailability,
    ) -> ArtistRefreshDecision {
        // The unknown artist and compilation labels are never asked about
        // (UI 3).
        if policy == .never || reference.key.isEmpty || ArtistIdentity.kind(forKey: reference.key) != .artist {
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
        let currentTime = now()
        if location.artistIDs.isEmpty {
            if let lookup = artistLookups[RequestKey(server: server, id: reference.key)],
               !CatalogCachePolicy.isStale(fetchedAt: lookup.date, now: currentTime)
            {
                return .skip(.skipped)
            }
            return .fetch
        }
        let answeredRecently = location.artistIDs.contains { id in
            guard let answered = artistAnswers[RequestKey(server: server, id: id)]?.fetchedAt else {
                return false
            }
            return currentTime.timeIntervalSince(answered) < CatalogCachePolicy.minimumRefreshInterval
        }
        if answeredRecently {
            return .skip(.skipped)
        }
        let entriesByID = Dictionary(location.entries.map { ($0.artistID, $0) }, uniquingKeysWith: { first, _ in first })
        let allFresh = location.artistIDs.allSatisfy { id in
            guard let entry = entriesByID[id], entry.isComplete || entry.state == .notFound else {
                return false
            }
            return !entry.isStale(now: currentTime)
        }
        return allFresh ? .skip(.skipped) : .fetch
    }

    /// Finds the artist's IDs by name when none is known, then asks for
    /// each ID's album list.
    private func refreshArtistFromServer(
        _ reference: ArtistReference,
        location: ArtistLocation,
        server: CatalogServerKey,
    ) async -> CatalogRefreshOutcome {
        var artistIDs = location.artistIDs
        if artistIDs.isEmpty {
            switch await lookUpArtist(reference, server: server) {
            case let .answer(found):
                artistIDs = found
            case .notFound:
                // A name the server does not have is not an error when the
                // library has the artist.
                return location.library == nil ? .notFound : .unchanged
            case let .failed(failure):
                return await .failed(availability(after: failure))
            }
        }
        var answered = false
        var firstFailure: CatalogAnswerFailure?
        for artistID in artistIDs.prefix(Self.artistServerIDLimit) {
            switch await fetchArtist(artistID, name: reference.name, server: server) {
            case .answer:
                answered = true
            case .notFound:
                break
            case let .failed(failure):
                firstFailure = firstFailure ?? failure
            }
        }
        if answered {
            return .updated
        }
        if let firstFailure {
            return await .failed(availability(after: firstFailure))
        }
        return location.library == nil ? .notFound : .unchanged
    }

    // MARK: - Reading

    func locateArtist(_ reference: ArtistReference, server: CatalogServerKey?) async -> ArtistLocation {
        var location = ArtistLocation()
        location.library = await readArtistLibrary(key: reference.key)
        guard let server, !reference.key.isEmpty, ArtistIdentity.kind(forKey: reference.key) == .artist else {
            return location
        }
        var artistIDs: [String] = []
        func add(_ id: String?) {
            if let id = id?.nilIfEmpty, !artistIDs.contains(id) {
                artistIDs.append(id)
            }
        }
        add(reference.serverID)
        let cached = await catalog.artists(artistKey: reference.key, server: server)
        cached.forEach { add($0.record.artistID) }
        artistLookups[RequestKey(server: server, id: reference.key)]?.artistIDs.forEach { add($0) }
        for (key, entry) in artistAnswers where key.server == server && ArtistIdentity.key(for: entry.name) == reference.key {
            add(entry.artistID)
        }
        location.artistIDs = Array(artistIDs.prefix(Self.artistServerIDLimit))

        for artistID in location.artistIDs {
            let stored = await catalog.storedArtist(id: artistID, server: server).map(ArtistServerEntry.init(stored:))
            let stub = cached.first { $0.record.artistID == artistID }.map(ArtistServerEntry.init(cached:))
            let session = artistAnswers[RequestKey(server: server, id: artistID)]
            if let entry = Self.best([stored, stub, session].compactMap(\.self)) {
                location.entries.append(entry)
            }
        }
        if !location.entries.contains(where: { $0.isComplete && $0.state == .present }) {
            location.stubAlbums = await catalog.albums(artistKey: reference.key, server: server).map(\.record)
        }
        return location
    }

    /// A complete answer beats a stub; among equals the newest wins.
    private static func best(_ entries: [ArtistServerEntry]) -> ArtistServerEntry? {
        entries.max { lhs, rhs in
            let left = (lhs.isComplete || lhs.state == .notFound ? 1 : 0, lhs.fetchedAt ?? .distantPast)
            let right = (rhs.isComplete || rhs.state == .notFound ? 1 : 0, rhs.fetchedAt ?? .distantPast)
            return left < right
        }
    }

    private func readArtistLibrary(key: String) async -> LibraryArtistPage? {
        do {
            let page = try await database.read { database in
                try database.artistPage(key: key, songLimit: Self.artistPageSongLimit)
            }
            rememberArtistLibrary(page, key: key)
            return page
        } catch {
            AppLog.error(self, "readArtistLibrary failed key=\(key) error=\(error)")
            // A failed read never drops what the page shows.
            return lastArtistLibrary[key]
        }
    }

    private func mergeArtist(
        _ reference: ArtistReference,
        _ location: ArtistLocation,
        availability: CatalogAvailability,
        refresh: CatalogRefreshOutcome?,
    ) -> ResolvedArtist {
        var resolved = ArtistMerge.resolve(
            reference: reference,
            library: location.library,
            server: location.entries,
            stubAlbums: location.stubAlbums,
            availability: availability,
            refresh: refresh,
        )
        for id in location.artistIDs where !resolved.serverArtistIDs.contains(id) {
            resolved.serverArtistIDs.append(id)
        }
        return resolved
    }

    /// Equal for the page: everything but the refresh outcome, the
    /// availability and the sources.
    private static func sameArtistContent(_ lhs: ResolvedArtist, _ rhs: ResolvedArtist) -> Bool {
        var left = lhs
        left.refresh = rhs.refresh
        left.availability = rhs.availability
        left.sources = rhs.sources
        return left == rhs
    }

    // MARK: - Server requests (shared per artist)

    private func fetchArtist(_ artistID: String, name: String, server: CatalogServerKey) async -> ServerFetch<CatalogArtist> {
        let key = RequestKey(server: server, id: artistID)
        if let running = artistRequests[key] {
            return await running.value
        }
        let task = Task { [apiClient, catalog, availability] () -> ServerFetch<CatalogArtist> in
            let requestedAt = Date()
            let result: Result<CatalogArtist?, Error>
            do {
                result = try await .success(apiClient.artist(id: artistID, bypassCache: true))
            } catch {
                result = .failure(error)
            }
            guard apiClient.catalogServerKey == server else {
                return .failed(.cancelled)
            }
            let outcome = await CatalogAnswerRecorder.recordArtist(
                result,
                artistID: artistID,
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
                guard case let .success(artist?) = result else {
                    return .failed(.invalidAnswer)
                }
                return .answer(artist)
            case let .failed(failure):
                await availability.reportFailure(failure)
                return .failed(failure)
            }
        }
        artistRequests[key] = task
        let value = await task.value
        if artistRequests[key] == task {
            artistRequests[key] = nil
        }
        switch value {
        case let .answer(artist):
            rememberArtist(ArtistServerEntry(answer: artist, requestedAt: now()), for: key)
        case .notFound:
            rememberArtist(.notFound(artistID: artistID, name: name, requestedAt: now()), for: key)
        case .failed:
            break
        }
        return value
    }

    /// `search3` by name, keeping only artists with the same identity key
    /// (UI 9): a near match would open somebody else's page.
    private func lookUpArtist(_ reference: ArtistReference, server: CatalogServerKey) async -> ServerFetch<[String]> {
        let requestedAt = Date()
        let found: [CatalogArtist]
        do {
            found = try await apiClient.searchArtists(query: reference.name, limit: Self.artistLookupLimit, offset: 0)
        } catch {
            guard let failure = CatalogAnswerRecorder.failure(for: error) else {
                return .notFound
            }
            await availability.reportFailure(failure)
            return .failed(failure)
        }
        guard apiClient.catalogServerKey == server else {
            return .failed(.cancelled)
        }
        await availability.reportAnswer()
        let matches = found.filter { ArtistIdentity.key(for: $0.attributes.name) == reference.key }
        if !matches.isEmpty {
            await CatalogAnswerRecorder.recordStubs(artists: matches, server: server, requestedAt: requestedAt, in: catalog)
        }
        let artistIDs = matches.map(\.id).filter { !$0.isEmpty }
        if artistLookups.count >= Self.rememberedLookupLimit {
            artistLookups.removeAll()
        }
        artistLookups[RequestKey(server: server, id: reference.key)] = (now(), artistIDs)
        return artistIDs.isEmpty ? .notFound : .answer(artistIDs)
    }

    private func rememberArtist(_ entry: ArtistServerEntry, for key: RequestKey) {
        if artistAnswers.updateValue(entry, forKey: key) == nil {
            artistAnswerOrder.append(key)
        }
        while artistAnswerOrder.count > Self.rememberedAnswerLimit {
            artistAnswers[artistAnswerOrder.removeFirst()] = nil
        }
    }

    private func rememberArtistLibrary(_ page: LibraryArtistPage?, key: String) {
        guard let page else {
            lastArtistLibrary[key] = nil
            return
        }
        if lastArtistLibrary[key] == nil, lastArtistLibrary.count >= Self.rememberedAnswerLimit {
            lastArtistLibrary.removeAll()
        }
        lastArtistLibrary[key] = page
    }

    /// Drops this session's artist answers for a server (sign-out).
    func forgetArtists(server: CatalogServerKey) {
        for key in artistAnswers.keys where key.server == server {
            artistAnswers[key] = nil
        }
        artistAnswerOrder.removeAll { $0.server == server }
        for key in artistLookups.keys where key.server == server {
            artistLookups[key] = nil
        }
    }
}
