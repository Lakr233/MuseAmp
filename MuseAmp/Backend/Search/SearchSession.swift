//
//  SearchSession.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// The only search type the interface talks to (SEARCH_DESIGN 4.1, 5.1).
/// It owns the query, scope, results, history and scroll anchor, and is
/// shared by the compact and sidebar Search screens.
///
/// Local results replace the old ones as soon as they are ready. Server
/// search waits 350 ms after typing (the Search key sends at once); stored
/// server matches show at once for every query and only a successful
/// answer replaces them (critique 7). Every answer carries the generation
/// it was asked for, so an old answer never replaces a newer one.
@MainActor
final class SearchSession {
    static let historyLimit = 20
    static let defaultServerDelay: Duration = .milliseconds(350)

    nonisolated enum ServerPhase: Hashable, Sendable {
        /// No query, or no server configured.
        case idle
        /// Waiting for typing to pause.
        case waiting
        case requesting
        case succeeded
        case failed
        case offline
    }

    private let engine: LibrarySearchEngine
    private let serverService: ServerSearchService
    private let serverKey: @MainActor () -> CatalogServerKey?
    private let availability: any SearchServerAvailability
    private let historyStore: SearchHistoryStore
    private let catalogCache: any SearchCatalogCache
    private let includesArtists: Bool
    private let serverDelay: Duration
    /// Debug builds only: the launch variable `MUSEAMP_SEARCH_STATE`
    /// (pending, failed, offline, preparing, loading) holds the screen in
    /// one state for screenshots, and nothing is sent to the server.
    private let forcedState: String?

    private let notificationCenter: NotificationCenter
    private let subject: CurrentValueSubject<SearchViewState, Never>
    private var cancellables = Set<AnyCancellable>()
    private nonisolated(unsafe) var observers: [any NSObjectProtocol] = []
    private var updatesTask: Task<Void, Never>?

    /// Bumped by every new query; local answers carry it.
    private var queryGeneration = 0
    /// Bumped by every new query and server change: stored matches and
    /// reconciled rows carry it.
    private var serverGeneration = 0
    /// Bumped with it and by every request sent (retry, network back):
    /// server answers and pages carry it.
    private var requestGeneration = 0
    private var local: LocalSearchResults?
    /// The scope `local` was searched in.
    private var localScope: SearchScope = .all
    private var stored = ServerSearchResults()
    private var serverPage: ServerSearchPage?
    private var reconciliation = ServerReconciliation(results: ServerSearchResults())
    private var expandedLyrics: Set<String> = []
    private(set) var serverPhase: ServerPhase = .idle

    private var localTask: Task<Void, Never>?
    /// Debug builds log how long each new query waited for its first local
    /// answer (SEARCH_DESIGN 4.5: 50 ms from keystroke to results).
    private var queryStartedAt: ContinuousClock.Instant?
    private var storedTask: Task<Void, Never>?
    private var serverTask: Task<Void, Never>?
    private var pagingTask: Task<Void, Never>?
    private var reconcileTask: Task<Void, Never>?

    /// Scroll position to carry over when the layout changes.
    var scrollAnchor: SearchRowID?

    /// The app's session: the shared availability monitor, stored server
    /// metadata, and the Clean Song Titles setting.
    convenience init(
        engine: LibrarySearchEngine,
        apiClient: APIClient,
        availability: ServerAvailabilityMonitor,
        history: SearchHistoryStore,
        catalogCache: any SearchCatalogCache,
        titleSettingChanges: AnyPublisher<Void, Never>,
    ) {
        self.init(
            engine: engine,
            client: apiClient,
            serverKey: { apiClient.catalogServerKey },
            availability: availability,
            history: history,
            catalogCache: catalogCache,
            titleSettingChanges: titleSettingChanges,
        )
    }

    /// `serverKey` is nil while no server is configured; nothing is then
    /// sent. `.serverConfigurationDidChange` is observed on
    /// `notificationCenter`. `titleSettingChanges` fires when the way
    /// titles are shown changes, and the shown query is searched again.
    /// Tests pass their own center and a shorter `serverDelay`.
    init(
        engine: LibrarySearchEngine,
        client: any SearchCatalogClient,
        serverKey: @escaping @MainActor () -> CatalogServerKey?,
        availability: any SearchServerAvailability,
        history: SearchHistoryStore,
        catalogCache: any SearchCatalogCache = EmptySearchCatalogCache(),
        includesArtists: Bool = false,
        titleSettingChanges: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
        notificationCenter: NotificationCenter = .default,
        serverDelay: Duration = SearchSession.defaultServerDelay,
    ) {
        self.engine = engine
        serverService = ServerSearchService(
            client: client,
            kinds: includesArtists ? Set(ServerSearchKind.allCases) : [.songs, .albums],
        )
        self.serverKey = serverKey
        self.availability = availability
        historyStore = history
        self.catalogCache = catalogCache
        self.includesArtists = includesArtists
        self.serverDelay = serverDelay
        self.notificationCenter = notificationCenter
        #if DEBUG
            forcedState = ProcessInfo.processInfo.environment["MUSEAMP_SEARCH_STATE"]
        #else
            forcedState = nil
        #endif
        subject = CurrentValueSubject(SearchViewState(history: history.load()))

        observeIndexUpdates()
        availability.networkStatePublisher
            .dropFirst()
            .sink { [weak self] state in
                self?.networkStateDidChange(state)
            }
            .store(in: &cancellables)
        titleSettingChanges
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.refreshResults()
            }
            .store(in: &cancellables)
        observers.append(notificationCenter.addObserver(
            forName: .serverConfigurationDidChange,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.serverConfigurationDidChange()
            }
        })
    }

    deinit {
        updatesTask?.cancel()
        localTask?.cancel()
        storedTask?.cancel()
        serverTask?.cancel()
        pagingTask?.cancel()
        reconcileTask?.cancel()
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
    }

    var state: SearchViewState {
        subject.value
    }

    /// Current value first.
    var statePublisher: AnyPublisher<SearchViewState, Never> {
        subject.eraseToAnyPublisher()
    }

    // MARK: - Input

    /// The screen appeared: build the index if it is not in memory.
    func activate() {
        Task { [engine] in
            await engine.prepare()
        }
    }

    /// Text that is still being composed (pinyin, kana) is ignored until it
    /// is confirmed. The same folded query searches nothing again.
    func updateText(_ text: String, isComposing: Bool) {
        guard !isComposing, text != state.text else {
            return
        }
        guard let query = SearchQuery(text) else {
            reset(text: text)
            return
        }
        if query.foldedKey == state.query?.foldedKey {
            update {
                $0.text = text
                $0.query = query
            }
            return
        }
        start(query, text: text)
    }

    func selectScope(_ scope: SearchScope) {
        guard scope != state.scope else {
            return
        }
        expandedLyrics = []
        update { $0.scope = scope }
        guard state.query != nil else {
            return
        }
        publish()
        runLocal()
    }

    /// The Search key, or a result was opened: keeps the query in history,
    /// and sends a server request that is still waiting or failed.
    func commit() {
        guard let query = state.query else {
            return
        }
        recordHistory(query)
        if serverPhase == .waiting || serverPhase == .failed {
            startServer(after: .zero)
        }
    }

    /// Back to no query; all work stops. The scope returns to All.
    func clear() {
        reset(text: "")
    }

    /// Loads the next server page of a scope when one of the last 5 rows of
    /// its server section appears.
    func loadMoreIfNeeded(after row: SearchRowID) {
        guard state.scope != .all, pagingTask == nil, let page = serverPage,
              let section = state.sections.first(where: { $0.kind.isServer && $0.rows.suffix(5).contains { $0.id == row } }),
              let kind = ServerSearchKind(section.kind), page.hasMore(kind)
        else {
            return
        }
        let generation = requestGeneration
        let requestedAt = Date()
        pagingTask = Task { [weak self, serverService] in
            let next = try? await serverService.nextPage(after: page, kind: kind)
            guard let self, generation == requestGeneration else {
                return
            }
            pagingTask = nil
            // A failed page is asked for again when its rows appear again.
            guard let next else {
                return
            }
            serverPage = next
            storeAnswer(next.added(since: page), requestedAt: requestedAt)
            reconcileServer()
        }
    }

    func expandLyrics(trackID: String) {
        guard expandedLyrics.insert(trackID).inserted else {
            return
        }
        publish()
    }

    /// Sends the query again, whatever the network monitor reports.
    func retryServer() {
        guard state.query != nil else {
            return
        }
        startServer(after: .zero, ignoringNetworkState: true)
    }

    func removeHistory(_ entry: String) {
        let history = state.history.filter { $0 != entry }
        historyStore.save(history)
        update { $0.history = history }
    }

    func clearHistory() {
        historyStore.clear()
        update { $0.history = [] }
    }

    /// Searches the shown query again in place: song titles are built at
    /// search time, so a change of Clean Song Titles needs a new answer.
    func refreshResults() {
        guard state.query != nil else {
            return
        }
        publish()
        runLocal()
    }

    /// Memory warning: drops the index unless a query is on screen.
    func releaseMemoryIfIdle() {
        guard state.query == nil else {
            return
        }
        Task { [engine] in
            await engine.releaseMemory()
        }
    }
}

// MARK: - Running a query

private extension SearchSession {
    func start(_ query: SearchQuery, text: String) {
        queryStartedAt = .now
        queryGeneration += 1
        serverGeneration += 1
        requestGeneration += 1
        cancelWork()
        local = nil
        stored = ServerSearchResults()
        serverPage = nil
        reconciliation = ServerReconciliation(results: ServerSearchResults())
        expandedLyrics = []
        // The old rows stay until the new local results replace them.
        update {
            $0.text = text
            $0.query = query
            $0.hasAnswer = false
        }
        runLocal()
        loadStored()
        startServer(after: serverDelay)
    }

    func reset(text: String) {
        queryGeneration += 1
        serverGeneration += 1
        requestGeneration += 1
        cancelWork()
        local = nil
        stored = ServerSearchResults()
        serverPage = nil
        reconciliation = ServerReconciliation(results: ServerSearchResults())
        expandedLyrics = []
        serverPhase = .idle
        scrollAnchor = nil
        subject.send(SearchViewState(text: text, history: state.history))
    }

    func cancelWork() {
        for task in [localTask, storedTask, serverTask, pagingTask, reconcileTask] {
            task?.cancel()
        }
        localTask = nil
        storedTask = nil
        serverTask = nil
        pagingTask = nil
        reconcileTask = nil
    }

    func runLocal() {
        guard let query = state.query else {
            return
        }
        localTask?.cancel()
        let generation = queryGeneration
        let scope = state.scope
        localTask = Task { [weak self, engine] in
            guard let results = try? await engine.search(query, scope: scope) else {
                return
            }
            // A newer search of the same query (after a library change or a
            // title setting change) replaced this one; it may finish first.
            guard let self, !Task.isCancelled, generation == queryGeneration, scope == state.scope,
                  forcedState != "loading"
            else {
                return
            }
            local = results
            localScope = scope
            publish()
            #if DEBUG
                if let startedAt = queryStartedAt {
                    queryStartedAt = nil
                    let elapsed = ContinuousClock.now - startedAt
                    let milliseconds = Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000
                    AppLog.info(self, "first local answer ms=\(String(format: "%.1f", milliseconds)) fuzzy=\(results.isFuzzy)")
                }
            #endif
        }
    }

    func observeIndexUpdates() {
        let updates = engine.updates
        updatesTask = Task { [weak self] in
            for await _ in updates {
                guard let self else {
                    return
                }
                indexDidUpdate()
            }
        }
    }

    /// A newer snapshot is in use: search again and check server rows
    /// against it; the rows change in place.
    func indexDidUpdate() {
        guard state.query != nil else {
            return
        }
        runLocal()
        reconcileServer()
    }

    func recordHistory(_ query: SearchQuery) {
        var history = state.history.filter { SearchQuery($0)?.foldedKey != query.foldedKey }
        history.insert(query.text, at: 0)
        history = Array(history.prefix(Self.historyLimit))
        historyStore.save(history)
        update { $0.history = history }
    }
}

// MARK: - Server

private extension SearchSession {
    /// Stored matches show at once, whatever the network (critique 7).
    func loadStored() {
        guard let query = state.query, let key = serverKey() else {
            return
        }
        let generation = serverGeneration
        storedTask?.cancel()
        storedTask = Task { [weak self, catalogCache] in
            let matches = await catalogCache.matches(for: query, serverKey: key)
            guard let self, generation == serverGeneration, !Task.isCancelled else {
                return
            }
            stored = ServerSearchService.rankStored(matches, query: query)
            if serverPage == nil {
                reconcileServer()
            }
        }
    }

    func startServer(after delay: Duration, ignoringNetworkState: Bool = false) {
        requestGeneration += 1
        serverTask?.cancel()
        pagingTask?.cancel()
        pagingTask = nil
        guard let query = state.query, let key = serverKey(), forcedState == nil else {
            serverPhase = .idle
            publish()
            return
        }
        if !ignoringNetworkState, availability.networkState == .offline {
            serverPhase = .offline
            publish()
            return
        }
        serverPhase = .waiting
        publish()
        let generation = requestGeneration
        serverTask = Task { [weak self] in
            if delay > .zero {
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
            }
            await self?.sendServer(query, key: key, generation: generation)
        }
    }

    func sendServer(_ query: SearchQuery, key: CatalogServerKey, generation: Int) async {
        guard generation == requestGeneration else {
            return
        }
        serverPhase = .requesting
        publish()
        let requestedAt = Date()
        do {
            let page = try await serverService.firstPage(for: query)
            guard generation == requestGeneration else {
                return
            }
            availability.serverRequestSucceeded()
            serverPage = page
            serverPhase = .succeeded
            storeAnswer(page.results, key: key, requestedAt: requestedAt)
            reconcileServer()
        } catch {
            guard generation == requestGeneration, !(error is CancellationError), !Task.isCancelled else {
                return
            }
            AppLog.warning(self, "server search failed, keeping shown rows error=\(error)")
            availability.serverRequestFailed(error)
            serverPhase = availability.networkState == .offline ? .offline : .failed
            publish()
        }
    }

    func storeAnswer(_ results: ServerSearchResults, key: CatalogServerKey? = nil, requestedAt: Date) {
        guard let key = key ?? serverKey(), !results.isEmpty else {
            return
        }
        Task { [catalogCache] in
            await catalogCache.store(results, serverKey: key, requestedAt: requestedAt)
        }
    }

    /// Live rows when the server answered, stored rows otherwise.
    var serverResults: ServerSearchResults {
        serverPage?.results ?? stored
    }

    /// Server rows show only after they were checked against the library,
    /// so a duplicate never appears and then vanishes.
    func reconcileServer() {
        let results = serverResults
        let generation = serverGeneration
        reconcileTask?.cancel()
        guard !results.isEmpty else {
            reconciliation = ServerReconciliation(results: ServerSearchResults())
            publish()
            return
        }
        reconcileTask = Task { [weak self, engine] in
            let reconciled = await engine.reconcile(results)
            guard let self, generation == serverGeneration, !Task.isCancelled else {
                return
            }
            reconciliation = reconciled
            publish()
        }
    }

    func networkStateDidChange(_ networkState: SearchNetworkState) {
        guard state.query != nil else {
            return
        }
        switch networkState {
        case .offline:
            if serverPhase == .waiting {
                serverTask?.cancel()
                serverPhase = .offline
                publish()
            }
        case .online:
            // Retries by itself when the network returns, or when another
            // request (an album page) reached the server again.
            if serverPhase == .offline || serverPhase == .failed {
                startServer(after: .zero)
            }
        case .unknown, .unreachable:
            break
        }
    }

    /// Another server or account: its rows and stored matches replace the
    /// old ones.
    func serverConfigurationDidChange() {
        serverGeneration += 1
        requestGeneration += 1
        stored = ServerSearchResults()
        serverPage = nil
        reconciliation = ServerReconciliation(results: ServerSearchResults())
        serverPhase = .idle
        guard state.query != nil else {
            return
        }
        publish()
        loadStored()
        startServer(after: .zero)
    }
}

// MARK: - Publishing

private extension SearchSession {
    func update(_ change: (inout SearchViewState) -> Void) {
        var next = state
        change(&next)
        guard next != state else {
            return
        }
        subject.send(next)
    }

    /// Composes the screen from what is known. Before the first local
    /// answer for a query the old rows stay, and server rows wait, so that
    /// local sections never push in above them.
    func publish() {
        guard let query = state.query else {
            return
        }
        let activity = currentActivity
        guard let local else {
            update { $0.activity = activity }
            return
        }
        var serverHasMore: Set<ServerSearchKind> = []
        if let serverPage, serverPhase == .succeeded {
            serverHasMore = Set(ServerSearchKind.allCases.filter(serverPage.hasMore))
        }
        // Until the new scope's answer arrives, the old one is cut to the
        // new scope's sections and caps, so a long list never flashes in All.
        let shownLocal = localScope == state.scope ? local : SearchResultComposer.adapting(local, to: state.scope)
        let composition = SearchComposition(
            query: query,
            scope: state.scope,
            local: shownLocal,
            server: reconciliation,
            serverHasMore: serverHasMore,
            expandedLyrics: expandedLyrics,
            includesArtists: includesArtists,
        )
        let sections = SearchResultComposer.sections(for: composition)
        update {
            $0.sections = sections
            $0.activity = activity
            $0.hasAnswer = true
        }
    }

    /// The last row: server trouble first, then a pending server answer,
    /// then lyrics still being read.
    var currentActivity: SearchActivity {
        switch forcedState {
        case "pending": return .searchingServer
        case "failed": return .serverFailed
        case "offline": return .offline
        case "preparing": return .preparingLyrics
        default: break
        }
        switch serverPhase {
        case .offline:
            return .offline
        case .failed:
            return .serverFailed
        case .waiting, .requesting:
            return .searchingServer
        case .idle, .succeeded:
            break
        }
        if let local, local.indexState == .metadataReady, state.query?.searchesLyrics == true {
            return .preparingLyrics
        }
        return .none
    }
}
