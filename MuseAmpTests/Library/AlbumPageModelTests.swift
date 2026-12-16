//
//  AlbumPageModelTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// The page model against a resolver the test scripts snapshot by snapshot.
@MainActor
struct AlbumPageModelTests {
    private let reference = AlbumReference(albumID: "al-1", title: "Days Gone By", artistName: "Jay Chou")

    private func makeModel(
        _ resolver: ScriptedAlbumUpdates,
        scheduler: ManualAlbumPageScheduler,
        availability: CurrentValueSubject<CatalogAvailability, Never> = CurrentValueSubject(.available),
        answers: PassthroughSubject<Void, Never> = PassthroughSubject(),
    ) -> AlbumPageModel {
        AlbumPageModel(
            reference: reference,
            resolver: resolver,
            availability: availability.eraseToAnyPublisher(),
            initialAvailability: availability.value,
            serverAnswers: answers.eraseToAnyPublisher(),
            scheduler: scheduler,
        )
    }

    // MARK: Loading

    @Test
    func `placeholders appear only after 300 ms, sized from the server's count`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.start()
        #expect(model.state.content == .loading(placeholders: nil))
        #expect(scheduler.pendingDelays == [AlbumPageModel.placeholderDelay])

        scheduler.fire(AlbumPageModel.placeholderDelay)
        #expect(model.state.content == .loading(placeholders: AlbumPageModel.defaultPlaceholderCount))

        await resolver.send(resolver.album(tracks: [], serverTrackCount: 12))
        #expect(model.state.content == .loading(placeholders: 12))

        await resolver.send(resolver.album(tracks: ["so-1"], refresh: .updated), finish: true)
        #expect(model.state.content == .tracks)
        #expect(!model.state.isRefreshing)
    }

    @Test
    func `rows known at once never show placeholders`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.start()
        await resolver.send(resolver.album(tracks: ["so-1", "so-2"]))
        #expect(scheduler.pendingDelays.isEmpty)
        #expect(model.state.content == .tracks)
    }

    // MARK: Failures

    @Test
    func `a failed refresh keeps every row and shows no message`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.setVisible(true)
        model.start()
        await resolver.send(resolver.album(tracks: ["so-1", "so-2"]))
        await resolver.send(resolver.album(tracks: ["so-1", "so-2"], refresh: .failed(.unreachable)), finish: true)

        #expect(model.state.album.tracks.map(\.songID) == ["so-1", "so-2"])
        #expect(model.state.content == .tracks)
        // Rows on screen: no retry loop.
        #expect(scheduler.pendingDelays.isEmpty)
    }

    @Test(arguments: [
        (CatalogAvailability.offline, AlbumPageModel.Message.offline),
        (.unreachable, .unreachable),
        (.notConfigured, .noServer),
    ])
    func `nothing known after a failure shows why`(failure: CatalogAvailability, message: AlbumPageModel.Message) async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let availability = CurrentValueSubject<CatalogAvailability, Never>(failure == .unreachable ? .available : failure)
        let model = makeModel(resolver, scheduler: scheduler, availability: availability)
        model.start()
        await resolver.send(resolver.album(tracks: [], refresh: .failed(failure)), finish: true)
        #expect(model.state.content == .message(message))
    }

    @Test
    func `not found with nothing downloaded says so and does not retry`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.setVisible(true)
        model.start()
        await resolver.send(resolver.album(tracks: [], serverState: .notFound, refresh: .notFound), finish: true)
        #expect(model.state.content == .message(.notFound))
        #expect(scheduler.pendingDelays.isEmpty)
    }

    @Test
    func `retries back off 2, 5, 15 and then 60 seconds, only while visible`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.start()
        await resolver.send(resolver.album(tracks: [], refresh: .failed(.unreachable)), finish: true)
        #expect(scheduler.pendingDelays.isEmpty, "hidden pages do not retry")

        model.setVisible(true)
        var delays: [TimeInterval] = []
        for _ in 0 ..< 5 {
            guard let delay = scheduler.pendingDelays.first(where: { $0 != AlbumPageModel.placeholderDelay }) else {
                Issue.record("no retry scheduled")
                return
            }
            delays.append(delay)
            scheduler.fire(delay)
            await resolver.send(resolver.album(tracks: [], refresh: .failed(.unreachable)), finish: true)
        }
        #expect(delays == [2, 5, 15, 60, 60])
        #expect(resolver.policies == [.ifStale, .ifStale, .ifStale, .ifStale, .ifStale, .ifStale])

        model.setVisible(false)
        #expect(scheduler.pendingDelays.isEmpty)
    }

    @Test
    func `the network returning, a server answer elsewhere and the foreground all run again at once`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let availability = CurrentValueSubject<CatalogAvailability, Never>(.offline)
        let answers = PassthroughSubject<Void, Never>()
        let model = makeModel(resolver, scheduler: scheduler, availability: availability, answers: answers)
        model.setVisible(true)
        model.start()
        await resolver.send(resolver.album(tracks: [], refresh: .failed(.offline)), finish: true)
        #expect(resolver.policies.count == 1)

        availability.send(.available)
        #expect(resolver.policies.count == 2)
        await resolver.send(resolver.album(tracks: [], refresh: .failed(.unreachable)), finish: true)

        answers.send()
        #expect(resolver.policies.count == 3)
        await resolver.send(resolver.album(tracks: [], refresh: .failed(.unreachable)), finish: true)

        model.appDidBecomeActive()
        #expect(resolver.policies.count == 4)
        await resolver.send(resolver.album(tracks: ["so-1"], refresh: .updated), finish: true)

        // Succeeded: nothing more runs on these signals.
        answers.send()
        model.appDidBecomeActive()
        #expect(resolver.policies.count == 4)
    }

    @Test
    func `a server answer does not rerun a hidden page or one whose rows are shown`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let answers = PassthroughSubject<Void, Never>()
        let model = makeModel(resolver, scheduler: scheduler, answers: answers)
        model.start()
        await resolver.send(resolver.album(tracks: [], refresh: .failed(.unreachable)), finish: true)
        answers.send()
        #expect(resolver.policies.count == 1, "hidden")

        model.setVisible(true)
        answers.send()
        #expect(resolver.policies.count == 2)
        await resolver.send(resolver.album(tracks: ["so-1"], refresh: .failed(.unreachable)), finish: true)
        answers.send()
        #expect(resolver.policies.count == 2, "rows shown, no retry timer")
    }

    @Test
    func `Try Again and pull to refresh ask past every cache, one update at a time`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.start()
        model.refresh()
        #expect(resolver.policies == [.ifStale], "a second update waits for the first")
        await resolver.send(resolver.album(tracks: [], refresh: .failed(.unreachable)), finish: true)

        model.retry()
        #expect(resolver.policies == [.ifStale, .always])
        await resolver.send(resolver.album(tracks: ["so-1"], refresh: .updated), finish: true)
        model.refresh()
        #expect(resolver.policies == [.ifStale, .always, .always])
        #expect(model.state.isRefreshing)
    }

    // MARK: Holding

    @Test
    func `updates wait while the list is touched and the newest is published once`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        var published: [AlbumPageModel.State] = []
        model.onStateChange = { published.append($0) }
        model.start()
        await resolver.send(resolver.album(tracks: ["so-1"]))
        let beforeHold = published.count

        model.beginHolding(.scrolling)
        model.beginHolding(.contextMenu)
        await resolver.send(resolver.album(tracks: ["so-1", "so-2"]))
        await resolver.send(resolver.album(tracks: ["so-1", "so-2", "so-3"], refresh: .updated), finish: true)
        #expect(published.count == beforeHold)
        #expect(model.state.album.tracks.count == 1)

        model.endHolding(.scrolling)
        #expect(published.count == beforeHold, "another hold is still active")
        model.endHolding(.contextMenu)
        #expect(published.count == beforeHold + 1)
        #expect(model.state.album.tracks.map(\.songID) == ["so-1", "so-2", "so-3"])
        #expect(!model.state.isRefreshing)
    }

    @Test
    func `a state equal to the shown one is not published`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        var published: [AlbumPageModel.State] = []
        model.onStateChange = { published.append($0) }
        model.start()
        await resolver.send(resolver.album(tracks: ["so-1"]))
        let count = published.count
        await resolver.send(resolver.album(tracks: ["so-1"]))
        #expect(published.count == count)
    }

    @Test
    func `downloaded songs are known at once while updates are held`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let model = makeModel(resolver, scheduler: ManualAlbumPageScheduler())
        var published = 0
        var downloadSignals = 0
        model.onStateChange = { _ in published += 1 }
        model.onDownloadedSongsChange = { downloadSignals += 1 }
        model.start()
        await resolver.send(resolver.album(tracks: ["so-1", "so-2"]))
        let beforeHold = published
        #expect(model.downloadedSongIDs.isEmpty)

        model.beginHolding(.accessibilityFocus)
        await resolver.send(resolver.album(tracks: ["so-1", "so-2"], downloaded: ["so-2"], refresh: .updated), finish: true)
        #expect(published == beforeHold)
        #expect(model.downloadedSongIDs == ["so-2"])
        #expect(downloadSignals == 1)
    }

    // MARK: Refreshing

    @Test
    func `an update's end is reported even while updates are held`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let model = makeModel(resolver, scheduler: ManualAlbumPageScheduler())
        var ended = 0
        model.onUpdateEnded = { ended += 1 }
        model.start()
        await resolver.send(resolver.album(tracks: ["so-1"], refresh: .skipped), finish: true)
        #expect(ended == 1)

        // Pulling the list is a touch, so the state waits; the spinner must
        // still end.
        model.beginHolding(.scrolling)
        model.refresh()
        #expect(model.isUpdating)
        await resolver.send(resolver.album(tracks: ["so-1"], refresh: .unchanged), finish: true)
        #expect(ended == 2)
        #expect(!model.isUpdating)
    }

    @Test
    func `a refresh asked for during an update runs only when that update did not ask the server`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let model = makeModel(resolver, scheduler: ManualAlbumPageScheduler())
        var ended = 0
        model.onUpdateEnded = { ended += 1 }
        model.start()
        model.refresh()
        await resolver.send(resolver.album(tracks: ["so-1"], refresh: .skipped), finish: true)
        #expect(resolver.policies == [.ifStale, .always])
        #expect(ended == 0, "the refresh is still running")
        model.refresh()
        await resolver.send(resolver.album(tracks: ["so-1"], refresh: .unchanged), finish: true)
        #expect(resolver.policies == [.ifStale, .always], "that update asked the server")
        #expect(ended == 1)
    }

    @Test
    func `a message stays up while the page tries again`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.setVisible(true)
        model.start()
        await resolver.send(resolver.album(tracks: [], refresh: .failed(.unreachable)), finish: true)
        var contents: [AlbumPageModel.Content] = []
        model.onStateChange = { contents.append($0.content) }

        scheduler.fire(2)
        scheduler.fire(AlbumPageModel.placeholderDelay)
        await resolver.send(resolver.album(tracks: []))
        await resolver.send(resolver.album(tracks: [], refresh: .failed(.unreachable)), finish: true)
        #expect(Set(contents) == [.message(.unreachable)])

        model.retry()
        await resolver.send(resolver.album(tracks: ["so-1"], refresh: .updated), finish: true)
        #expect(contents.last == .tracks)
        #expect(!contents.contains {
            if case .loading = $0 {
                true
            } else {
                false
            }
        })
    }

    @Test
    func `offline gives way to placeholders when the network is back and the answer is slow`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let availability = CurrentValueSubject<CatalogAvailability, Never>(.offline)
        let model = makeModel(resolver, scheduler: scheduler, availability: availability)
        model.setVisible(true)
        model.start()
        await resolver.send(resolver.album(tracks: [], refresh: .failed(.offline)), finish: true)
        #expect(model.state.content == .message(.offline))

        availability.send(.available)
        #expect(model.state.content == .message(.offline), "no blink before the answer")
        scheduler.fire(AlbumPageModel.placeholderDelay)
        #expect(model.state.content == .loading(placeholders: AlbumPageModel.defaultPlaceholderCount))
    }

    // MARK: Library changes

    @Test
    func `a library change during an update is read once after it`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.start()
        await resolver.send(resolver.album(tracks: ["so-1", "so-2"]))
        model.libraryDidChange(nil)
        model.libraryDidChange(nil)
        #expect(resolver.storedReads == 0)

        resolver.storedAnswer = resolver.album(tracks: ["so-2"])
        await resolver.send(resolver.album(tracks: ["so-1", "so-2"], refresh: .unchanged), finish: true)
        #expect(await waitUntil { resolver.storedReads == 1 && model.state.album.tracks.count == 1 })
        #expect(model.state.album.tracks.map(\.songID) == ["so-2"])
    }

    @Test
    func `library changes for other albums are ignored`() async {
        let resolver = ScriptedAlbumUpdates(reference: reference)
        let scheduler = ManualAlbumPageScheduler()
        let model = makeModel(resolver, scheduler: scheduler)
        model.start()
        await resolver.send(resolver.album(tracks: ["so-1"], refresh: .unchanged), finish: true)

        model.libraryDidChange(LibraryChange(albumIDs: ["al-2"], generation: 1))
        model.libraryDidChange(LibraryChange(insertedTrackIDs: ["other"], generation: 2))
        #expect(resolver.storedReads == 0)

        model.libraryDidChange(LibraryChange(deletedTrackIDs: ["so-1"], generation: 3))
        #expect(await waitUntil { resolver.storedReads == 1 })
    }
}

/// Snapshots arrive when the test sends them.
final nonisolated class ScriptedAlbumUpdates: AlbumUpdatesProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let reference: AlbumReference
    private var continuations: [AsyncStream<ResolvedAlbum>.Continuation] = []
    private var storedPolicies: [CatalogRefreshPolicy] = []
    private var storedReadCount = 0
    private var storedValue: ResolvedAlbum?

    init(reference: AlbumReference) {
        self.reference = reference
    }

    var policies: [CatalogRefreshPolicy] {
        lock.withLock { storedPolicies }
    }

    var storedReads: Int {
        lock.withLock { storedReadCount }
    }

    var storedAnswer: ResolvedAlbum? {
        get { lock.withLock { storedValue } }
        set { lock.withLock { storedValue = newValue } }
    }

    func albumUpdates(for _: AlbumReference, refresh: CatalogRefreshPolicy) -> AsyncStream<ResolvedAlbum> {
        let (stream, continuation) = AsyncStream<ResolvedAlbum>.makeStream()
        lock.withLock {
            continuations.append(continuation)
            storedPolicies.append(refresh)
        }
        return stream
    }

    func storedAlbum(for _: AlbumReference) async -> ResolvedAlbum {
        lock.withLock {
            storedReadCount += 1
            return storedValue ?? album(tracks: [], refresh: .skipped)
        }
    }

    /// Sends to the newest stream, then lets the page model take it.
    @MainActor
    func send(_ album: ResolvedAlbum, finish: Bool = false) async {
        let continuation = lock.withLock { continuations.last }
        continuation?.yield(album)
        if finish {
            continuation?.finish()
        }
        // The model reads on the main actor; give its task a few turns.
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }

    func album(
        tracks: [String],
        downloaded: Set<String> = [],
        serverTrackCount: Int? = nil,
        serverState: CatalogEntityState? = nil,
        refresh: CatalogRefreshOutcome? = nil,
    ) -> ResolvedAlbum {
        ResolvedAlbum(
            reference: reference,
            albumID: reference.albumID,
            title: reference.title,
            artistLine: reference.artistName,
            artists: [],
            isCompilation: false,
            artwork: nil,
            year: nil,
            genre: nil,
            tracks: tracks.map { songID in
                ResolvedAlbumTrack(
                    songID: songID,
                    occurrence: 0,
                    title: songID,
                    artistName: "Jay Chou",
                    credits: [],
                    discNumber: 1,
                    trackNumber: nil,
                    durationSeconds: 200,
                    isExplicit: false,
                    isDownloaded: downloaded.contains(songID),
                    artwork: nil,
                    localRecord: nil,
                    catalogSong: nil,
                )
            },
            serverTrackCount: serverTrackCount,
            serverState: serverState,
            availability: .available,
            sources: tracks.isEmpty ? [.hints] : [.server],
            refresh: refresh,
        )
    }
}
