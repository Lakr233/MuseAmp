//
//  ArtistPageModelTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// The artist page's own rules on the shared page model, against a
/// resolver the test scripts snapshot by snapshot (UI 4). The model's
/// common rules are covered by `AlbumPageModelTests`.
@MainActor
struct ArtistPageModelTests {
    private let reference = ArtistReference(name: "Adele")

    private func makeModel(
        _ resolver: ScriptedArtistUpdates,
        scheduler: ManualAlbumPageScheduler,
        availability: CurrentValueSubject<CatalogAvailability, Never> = CurrentValueSubject(.available),
        answers: PassthroughSubject<Void, Never> = PassthroughSubject(),
    ) -> ArtistPageModel {
        ArtistPageModel(
            reference: reference,
            resolver: resolver,
            availability: availability.eraseToAnyPublisher(),
            initialAvailability: availability.value,
            serverAnswers: answers.eraseToAnyPublisher(),
            scheduler: scheduler,
        )
    }

    @Test
    func `music in the library shows at once, without placeholders`() async {
        let resolver = ScriptedArtistUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.start()
        await resolver.send(resolver.artist(own: ["al-25"]))
        #expect(model.state.content == .tracks)
        #expect(model.state.artist.ownAlbums.map(\.id) == ["al-25"])
        #expect(scheduler.pendingDelays.isEmpty)
    }

    @Test
    func `an artist the server no longer has says so, unless the library has it`() async {
        let resolver = ScriptedArtistUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.start()
        await resolver.send(resolver.artist(serverState: .notFound, refresh: .notFound), finish: true)
        #expect(model.state.content == .message(.notFound))

        let local = ScriptedArtistUpdates(reference: reference)
        let localModel = makeModel(local, scheduler: ManualAlbumPageScheduler())
        localModel.start()
        await local.send(local.artist(own: ["al-25"], serverState: .notFound, refresh: .unchanged), finish: true)
        #expect(localModel.state.content == .tracks)
    }

    @Test
    func `a library change for another artist is ignored`() async {
        let resolver = ScriptedArtistUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.start()
        await resolver.send(resolver.artist(own: ["al-25"], refresh: .unchanged), finish: true)
        model.libraryDidChange(LibraryChange(artistKeys: [ArtistIdentity.key(for: "Someone Else")]))
        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(resolver.storedReads == 0)

        resolver.storedAnswer = resolver.artist(own: ["al-25", "al-30"], refresh: .skipped)
        model.libraryDidChange(LibraryChange(artistKeys: [reference.key]))
        #expect(await waitUntil { model.state.artist.ownAlbums.count == 2 })
        #expect(resolver.storedReads == 1)
    }
}

/// Hands the page model snapshots one at a time.
final nonisolated class ScriptedArtistUpdates: ArtistUpdatesProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let reference: ArtistReference
    private var continuations: [AsyncStream<ResolvedArtist>.Continuation] = []
    private var storedPolicies: [CatalogRefreshPolicy] = []
    private var storedReadCount = 0
    private var storedValue: ResolvedArtist?

    init(reference: ArtistReference) {
        self.reference = reference
    }

    var policies: [CatalogRefreshPolicy] {
        lock.withLock { storedPolicies }
    }

    var storedReads: Int {
        lock.withLock { storedReadCount }
    }

    var storedAnswer: ResolvedArtist? {
        get { lock.withLock { storedValue } }
        set { lock.withLock { storedValue = newValue } }
    }

    func artistUpdates(for _: ArtistReference, refresh: CatalogRefreshPolicy) -> AsyncStream<ResolvedArtist> {
        let (stream, continuation) = AsyncStream<ResolvedArtist>.makeStream()
        lock.withLock {
            continuations.append(continuation)
            storedPolicies.append(refresh)
        }
        return stream
    }

    func storedArtist(for _: ArtistReference) async -> ResolvedArtist {
        lock.withLock {
            storedReadCount += 1
            return storedValue ?? artist(refresh: .skipped)
        }
    }

    @MainActor
    func send(_ artist: ResolvedArtist, finish: Bool = false) async {
        let continuation = lock.withLock { continuations.last }
        continuation?.yield(artist)
        if finish {
            continuation?.finish()
        }
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    func artist(
        own: [String] = [],
        serverState: CatalogEntityState? = nil,
        refresh: CatalogRefreshOutcome? = nil,
    ) -> ResolvedArtist {
        ResolvedArtist(
            reference: reference,
            name: reference.name,
            kind: .artist,
            artwork: nil,
            serverArtistIDs: ["ar-1"],
            ownAlbums: own.map { ResolvedArtistAlbum(id: $0, title: $0, artistName: reference.name, downloadedTrackCount: 1) },
            appearsOn: [],
            songs: [],
            songCount: own.count,
            isInLibrary: !own.isEmpty,
            serverState: serverState,
            availability: .available,
            sources: [.library],
            refresh: refresh,
        )
    }
}
