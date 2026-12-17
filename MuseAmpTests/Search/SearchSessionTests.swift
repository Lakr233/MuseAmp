import Combine
import ConfigurableKit
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing

@MainActor
final class FakeSearchAvailability: SearchServerAvailability {
    let availabilityPublisher = CurrentValueSubject<CatalogAvailability, Never>(.available)
    private(set) var finishedRequests: [Bool] = []

    func set(_ state: CatalogAvailability) {
        availabilityPublisher.send(state)
    }

    func serverRequestSucceeded() {
        finishedRequests.append(true)
    }

    func serverRequestFailed(_: any Error) {
        finishedRequests.append(false)
    }
}

final nonisolated class FakeSearchCatalogCache: SearchCatalogCache, @unchecked Sendable {
    private let lock = NSLock()
    private var storedByServer: [CatalogServerKey: ServerSearchResults] = [:]
    private var storedAnswers: [(ServerSearchResults, CatalogServerKey)] = []

    func setStored(_ results: ServerSearchResults, for server: CatalogServerKey) {
        lock.withLock { storedByServer[server] = results }
    }

    var answers: [(ServerSearchResults, CatalogServerKey)] {
        lock.withLock { storedAnswers }
    }

    func matches(for _: SearchQuery, serverKey: CatalogServerKey) async -> ServerSearchResults {
        lock.withLock { storedByServer[serverKey] ?? ServerSearchResults() }
    }

    func store(_ results: ServerSearchResults, serverKey: CatalogServerKey, requestedAt _: Date) async {
        lock.withLock { storedAnswers.append((results, serverKey)) }
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(3)))
final class SearchSessionTests {
    let source: FakeLibrarySearchSource
    let client = FakeSearchCatalogClient()
    let availability = FakeSearchAvailability()
    let cache = FakeSearchCatalogCache()
    let historyKey = "SearchSessionTests-\(UUID().uuidString)"
    /// The Search History switch these sessions read.
    let historyEnabledKey = "SearchSessionTests-enabled-\(UUID().uuidString)"
    /// Other suites change the server preferences in parallel; the session
    /// listens here instead of on the default center.
    let notificationCenter = NotificationCenter()
    var serverKey: CatalogServerKey? = CatalogServerKey(rawValue: "server-a")
    private var engine: LibrarySearchEngine?

    init() {
        source = FakeLibrarySearchSource(
            tracks: [
                searchTrack("t1", title: "Rainy Day", artist: "Local Band", album: "Weather"),
                searchTrack("t2", title: "Untitled", artist: "Someone", album: "Unknown Album", albumID: "srv-album-7"),
            ],
            lyrics: ["t1": "[00:01.00]it rains again\n[00:02.00]rain on me\n[00:03.00]more rain\n[00:04.00]rain rain"],
        )
    }

    deinit {
        UserDefaults.standard.removeObject(forKey: historyKey)
        UserDefaults.standard.removeObject(forKey: historyEnabledKey)
    }

    private func makeSession(serverDelay: Duration = .milliseconds(10)) async -> SearchSession {
        let engine = await makeReadyEngine(source)
        self.engine = engine
        return SearchSession(
            engine: engine,
            client: client,
            serverKey: { [unowned self] in serverKey },
            availability: availability,
            history: SearchHistoryStore(key: historyKey, enabledKey: historyEnabledKey),
            catalogCache: cache,
            notificationCenter: notificationCenter,
            serverDelay: serverDelay,
        )
    }

    private func settle(_ session: SearchSession, until condition: (SearchViewState) -> Bool) async -> Bool {
        await eventually { condition(session.state) }
    }

    private func kinds(_ session: SearchSession) -> [SearchSectionKind] {
        session.state.sections.map(\.kind)
    }

    private func rowIDs(_ session: SearchSession, _ kind: SearchSectionKind) -> [SearchRowID] {
        session.state.sections.first { $0.kind == kind }?.rows.map(\.id) ?? []
    }

    // MARK: Typing

    @Test
    func `text still being composed searches nothing`() async {
        let session = await makeSession()
        session.updateText("rai", isComposing: true)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(session.state.query == nil)
        #expect(client.calls.isEmpty)
    }

    @Test
    func `local results arrive, then the server answer, in fixed places`() async {
        client.setResponder { _ in ServerSearchResults(songs: [catalogSong("srv-1", title: "Rain Song", artist: "Far Band")]) }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)

        #expect(await settle(session) { $0.hasAnswer && $0.activity == .none && $0.sections.contains { $0.kind == .serverSongs } })
        #expect(kinds(session).first == .songs)
        #expect(kinds(session).last == .serverSongs)
        #expect(rowIDs(session, .songs) == [.song("t1")])
        #expect(rowIDs(session, .serverSongs) == [.serverSong("srv-1")])
        #expect(await eventually { !self.cache.answers.isEmpty })
        #expect(cache.answers.map(\.1) == [CatalogServerKey(rawValue: "server-a")])
    }

    @Test
    func `the same folded query is not searched again`() async {
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        #expect(await settle(session) { $0.hasAnswer && $0.activity == .none })
        let calls = client.calls.count
        session.updateText("RAIN", isComposing: false)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(client.calls.count == calls)
        #expect(session.state.text == "RAIN")
    }

    @Test
    func `an old server answer never replaces a newer one`() async {
        client.setResponder { call in
            if call.query == "rainy" {
                try await Task.sleep(for: .milliseconds(300))
                return ServerSearchResults(songs: [catalogSong("old", title: "Rainy Old")])
            }
            return ServerSearchResults(songs: [catalogSong("new", title: "Rain New")])
        }
        let session = await makeSession()
        session.updateText("rainy", isComposing: false)
        session.commit()
        #expect(await eventually { self.client.calls.contains { $0.query == "rainy" } })
        session.updateText("rain", isComposing: false)
        session.commit()

        #expect(await settle(session) { $0.sections.contains { $0.kind == .serverSongs } })
        try? await Task.sleep(for: .milliseconds(400))
        #expect(rowIDs(session, .serverSongs) == [.serverSong("new")])
        #expect(session.state.query?.text == "rain")
    }

    @Test
    func `a search cancelled by a library change never replaces the newer answer`() async {
        let session = await makeSession()
        // The first search stops while it reads the lyrics of its hit.
        let gate = source.holdNextLyricsRead(of: "t1")
        session.updateText("rain", isComposing: false)
        #expect(await eventually { gate.isHolding })

        // The song is renamed: the session searches again and shows it.
        source.upsert(searchTrack("t1", title: "Rainy Night", artist: "Local Band", album: "Weather"))
        engine?.handle(LibraryChange(updatedTrackIDs: ["t1"]))
        #expect(await settle(session) { _ in self.songTitles(session) == ["Rainy Night"] })

        // The cancelled search finishes late with the old title.
        gate.open()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(songTitles(session) == ["Rainy Night"])
    }

    private func songTitles(_ session: SearchSession) -> [String] {
        session.state.sections.first { $0.kind == .songs }?.rows.compactMap { row in
            guard case let .song(hit) = row else { return nil }
            return hit.title.text
        } ?? []
    }

    @Test
    func `clearing stops everything and returns to All`() async {
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        session.selectScope(.songs)
        session.clear()
        #expect(session.state == SearchViewState(history: session.state.history))
        #expect(session.serverPhase == .idle)
    }

    // MARK: Server trouble

    @Test
    func `a server failure keeps the local rows and says so`() async {
        client.setResponder { _ in throw FakeSearchCatalogClient.Failure() }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)

        // The failure may come before the rows: it waits only for the
        // server delay, while the rows wait for the engine.
        #expect(await settle(session) { _ in self.rowIDs(session, .songs) == [.song("t1")] })
        #expect(await settle(session) { $0.activity == .serverFailed })
        #expect(rowIDs(session, .songs) == [.song("t1")])
        #expect(availability.finishedRequests == [false])
    }

    @Test
    func `stored server results show at once and stay when the server cannot be reached`() async {
        cache.setStored(
            ServerSearchResults(albums: [catalogAlbum("stored-1", title: "Rain Album", artist: "Far Band")]),
            for: CatalogServerKey(rawValue: "server-a"),
        )
        client.setResponder { _ in throw FakeSearchCatalogClient.Failure() }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)

        #expect(await settle(session) { _ in self.rowIDs(session, .serverAlbums) == [.serverAlbum("stored-1")] })
        #expect(await settle(session) { $0.activity == .serverFailed })
        #expect(rowIDs(session, .serverAlbums) == [.serverAlbum("stored-1")])
    }

    @Test
    func `a successful answer replaces the stored results`() async {
        cache.setStored(
            ServerSearchResults(albums: [catalogAlbum("stored-1", title: "Rain Album", artist: "Far Band")]),
            for: CatalogServerKey(rawValue: "server-a"),
        )
        client.setResponder { _ in ServerSearchResults(albums: [catalogAlbum("live-1", title: "Rain Live", artist: "Far Band")]) }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)

        #expect(await settle(session) { $0.activity == .none && $0.sections.contains { $0.kind == .serverAlbums } })
        #expect(rowIDs(session, .serverAlbums) == [.serverAlbum("live-1")])
    }

    @Test
    func `offline sends nothing and retries by itself when the network returns`() async {
        availability.set(.offline)
        client.setResponder { _ in ServerSearchResults(songs: [catalogSong("srv-1", title: "Rain Song")]) }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)

        #expect(await settle(session) { $0.activity == .offline && $0.hasAnswer })
        #expect(client.calls.isEmpty)

        availability.set(.available)
        #expect(await settle(session) { $0.activity == .none && $0.sections.contains { $0.kind == .serverSongs } })
    }

    @Test
    func `retry sends again whatever the monitor says`() async {
        client.setResponder { _ in throw FakeSearchCatalogClient.Failure() }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        #expect(await settle(session) { $0.activity == .serverFailed })

        client.setResponder { _ in ServerSearchResults(songs: [catalogSong("srv-1", title: "Rain Song")]) }
        availability.set(.offline)
        session.retryServer()
        #expect(await settle(session) { $0.sections.contains { $0.kind == .serverSongs } })
    }

    @Test
    func `another server drops the old rows and asks the new one`() async {
        client.setResponder { _ in ServerSearchResults(songs: [catalogSong("a-1", title: "Rain A")]) }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        #expect(await settle(session) { $0.sections.contains { $0.kind == .serverSongs } })

        serverKey = CatalogServerKey(rawValue: "server-b")
        client.setResponder { _ in
            try await Task.sleep(for: .milliseconds(200))
            return ServerSearchResults(songs: [catalogSong("b-1", title: "Rain B")])
        }
        notificationCenter.post(name: .serverConfigurationDidChange, object: nil)

        #expect(await settle(session) { !$0.sections.contains { $0.kind == .serverSongs } })
        #expect(await settle(session) { _ in self.rowIDs(session, .serverSongs) == [.serverSong("b-1")] })
    }

    @Test
    func `no server configured sends nothing`() async {
        serverKey = nil
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        #expect(await settle(session) { $0.hasAnswer && $0.activity == .none })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(client.calls.isEmpty)
    }

    // MARK: Duplicates

    @Test
    func `a server row already on the device lists the local copy instead`() async {
        // t2 was downloaded as "Unknown Album" and matches nothing itself.
        client.setResponder { _ in
            ServerSearchResults(
                songs: [catalogSong("t2", title: "Rain Dance", artist: "Someone")],
                albums: [catalogAlbum("srv-album-7", title: "Rain Collection", artist: "Someone", trackCount: 1)],
            )
        }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)

        #expect(await settle(session) { _ in self.rowIDs(session, .songs).contains(.song("t2")) })
        #expect(rowIDs(session, .songs) == [.song("t1"), .song("t2")])
        #expect(rowIDs(session, .albums).contains(.album("srv-album-7")))
        #expect(!kinds(session).contains(.serverSongs))
        #expect(!kinds(session).contains(.serverAlbums))
    }

    // MARK: Scopes, lyrics, paging

    @Test
    func `a scope shows its local section with the server one after it`() async {
        client.setResponder { _ in
            ServerSearchResults(
                songs: [catalogSong("srv-1", title: "Rain Song")],
                albums: [catalogAlbum("srv-a", title: "Rain Album")],
            )
        }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        #expect(await settle(session) { $0.sections.contains { $0.kind == .serverAlbums } })

        session.selectScope(.songs)
        #expect(await settle(session) { _ in self.kinds(session) == [.songs, .serverSongs] })
        #expect(session.state.sections.allSatisfy { !$0.canShowAll })
    }

    @Test
    func `going back to All never shows a scope's long list`() async {
        source.setTracks((1 ... 8).map { searchTrack("r\($0)", title: "Rain \($0)", album: "A\($0)") })
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        session.selectScope(.songs)
        #expect(await settle(session) { _ in self.rowIDs(session, .songs).count == 8 })

        session.selectScope(.all)
        // Synchronously, before All's own answer arrives.
        #expect(rowIDs(session, .songs).count == 5)
        #expect(session.state.sections.first { $0.kind == .songs }?.canShowAll == true)
    }

    @Test
    func `the Lyrics scope lists two more passages, then all after More`() async {
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        session.selectScope(.lyrics)
        #expect(await settle(session) { _ in self.rowIDs(session, .lyrics).contains(.moreLyrics("t1")) })
        func passageCount() -> Int {
            rowIDs(session, .lyrics).count(where: {
                if case .lyricsPassage = $0 {
                    true
                } else {
                    false
                }
            })
        }
        let collapsed = rowIDs(session, .lyrics)
        #expect(collapsed.first == .lyrics("t1"))
        #expect(passageCount() == 2)

        session.expandLyrics(trackID: "t1")
        // Four lines sing "rain": the best one, then the three others.
        #expect(!rowIDs(session, .lyrics).contains(.moreLyrics("t1")))
        #expect(passageCount() == 3)
    }

    @Test
    func `the last rows of a server scope load the next page`() async {
        client.setResponder { call in
            let count = call.songs.count == 0 ? 0 : (call.songs.offset == 0 ? 25 : 3)
            return ServerSearchResults(songs: (0 ..< count).map { catalogSong("s\(call.songs.offset + $0)", title: "Rain \($0)") })
        }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        session.selectScope(.songs)
        #expect(await settle(session) { _ in self.rowIDs(session, .serverSongs).count == 25 })

        session.loadMoreIfNeeded(after: .serverSong("s24"))
        #expect(await settle(session) { _ in self.rowIDs(session, .serverSongs).count == 28 })
        #expect(client.calls.last?.songs == SearchPageWindow(count: 25, offset: 25))
    }

    @Test
    func `All offers Show All while the server may have more`() async {
        client.setResponder { call in
            ServerSearchResults(songs: (0 ..< (call.songs.count == 0 ? 0 : 25)).map { catalogSong("s\($0)", title: "Rain \($0)") })
        }
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        #expect(await settle(session) { _ in self.rowIDs(session, .serverSongs).count == 5 })
        #expect(session.state.sections.first { $0.kind == .serverSongs }?.canShowAll == true)
    }

    // MARK: History

    @Test
    func `history is kept only on commit, once per folded query`() async {
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        #expect(await settle(session) { $0.hasAnswer })
        #expect(session.state.history.isEmpty)

        session.commit()
        #expect(session.state.history == ["rain"])

        session.updateText("Rainy", isComposing: false)
        session.updateText("RAIN", isComposing: false)
        session.commit()
        #expect(session.state.history == ["RAIN"])
        #expect(SearchHistoryStore(key: historyKey).load() == ["RAIN"])

        session.removeHistory("RAIN")
        #expect(session.state.history.isEmpty)
    }

    @Test
    func `with search history off nothing is kept or shown, and kept entries show again when it is back on`() async {
        SearchHistoryStore(key: historyKey).save(["lantern"])
        ConfigurableKit.set(value: false, forKey: historyEnabledKey)
        let session = await makeSession()
        #expect(session.state.history.isEmpty)

        session.updateText("rain", isComposing: false)
        #expect(await settle(session) { $0.hasAnswer })
        session.commit()
        #expect(session.state.history.isEmpty)
        #expect(SearchHistoryStore(key: historyKey).load() == ["lantern"])

        ConfigurableKit.set(value: true, forKey: historyEnabledKey)
        #expect(await settle(session) { $0.history == ["lantern"] })

        session.commit()
        #expect(session.state.history == ["rain", "lantern"])
    }

    @Test
    func `turning search history off hides the shown entries without deleting them`() async {
        let session = await makeSession()
        session.updateText("rain", isComposing: false)
        #expect(await settle(session) { $0.hasAnswer })
        session.commit()
        #expect(session.state.history == ["rain"])

        ConfigurableKit.set(value: false, forKey: historyEnabledKey)
        #expect(await settle(session) { $0.history.isEmpty })
        #expect(SearchHistoryStore(key: historyKey).load() == ["rain"])
    }
}
