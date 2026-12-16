//
//  ArtistPageModel.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation
import MuseAmpDatabaseKit

/// The artist page without its views (UI 4 and 8): which state the page is
/// in, when it asks the server again, and when it holds updates back.
/// Merging belongs to `ArtistMerge`. The rules are the album page's
/// (`AlbumPageModel`):
///
/// - The library and stored data show at once; the server answers behind
///   them and updates the page in place.
/// - One update runs at a time; a library change waits for it.
/// - With nothing to show after a failure it retries after 2, 5, 15 and
///   then every 60 seconds while visible, and at once when the network
///   returns, the app comes to the foreground or another request succeeds.
/// - While the list is touched nothing is published; the newest state is
///   published when the last touch ends.
@MainActor
final class ArtistPageModel {
    typealias Message = AlbumPageModel.Message
    typealias HoldReason = AlbumPageModel.HoldReason

    enum Content: Hashable {
        /// Albums or songs to show.
        case items
        /// Nothing to show yet and an update is running. `placeholders` is
        /// nil for the first 300 ms.
        case loading(placeholders: Int?)
        case message(Message)
        /// The server knows the artist but lists nothing.
        case empty
    }

    struct State: Hashable {
        /// `refresh` is always nil here and `availability` is the live
        /// value, so a refresh that changes nothing publishes nothing.
        var artist: ResolvedArtist
        var content: Content
        var isRefreshing: Bool
    }

    private enum Phase: Equatable {
        case refreshing
        case finished(CatalogRefreshOutcome)
    }

    static let retryDelays: [TimeInterval] = [2, 5, 15, 60]
    static let placeholderDelay: TimeInterval = 0.3
    /// Six album rows, as many as the page shows before Show All.
    static let placeholderCount = 6

    let reference: ArtistReference
    private(set) var state: State
    var onStateChange: ((State) -> Void)?
    /// Called when an update ends, after its state was published or held.
    var onUpdateEnded: (() -> Void)?

    private let resolver: ArtistUpdatesProviding
    private let scheduler: AlbumPageScheduling
    private var artist: ResolvedArtist
    private var phase: Phase
    private var liveAvailability: CatalogAvailability
    private var updateTask: Task<Void, Never>?
    private var refreshRequested = false
    private var messageBeforeUpdate: Message?
    private var updateGeneration = 0
    private var libraryTask: Task<Void, Never>?
    private var libraryChangePending = false
    private var holdReasons: Set<HoldReason> = []
    private var isVisible = false
    private var retryAttempt = 0
    private var retryTimer: AlbumPageTimer?
    private var placeholderTimer: AlbumPageTimer?
    private var placeholdersDue = false
    private var hasStarted = false
    private var cancellables: Set<AnyCancellable> = []

    init(
        reference: ArtistReference,
        resolver: ArtistUpdatesProviding,
        availability: AnyPublisher<CatalogAvailability, Never>,
        initialAvailability: CatalogAvailability,
        serverAnswers: AnyPublisher<Void, Never>,
        scheduler: AlbumPageScheduling = TaskAlbumPageScheduler(),
    ) {
        self.reference = reference
        self.resolver = resolver
        self.scheduler = scheduler
        liveAvailability = initialAvailability
        let hints = ArtistMerge.resolve(
            reference: reference,
            library: nil,
            server: [],
            availability: initialAvailability,
            refresh: nil,
        )
        artist = hints
        phase = .refreshing
        state = State(artist: hints, content: .loading(placeholders: nil), isRefreshing: true)

        availability
            .removeDuplicates()
            .sink { [weak self] value in
                self?.availabilityDidChange(value)
            }
            .store(in: &cancellables)
        serverAnswers
            .sink { [weak self] in
                self?.serverDidAnswer()
            }
            .store(in: &cancellables)
    }

    convenience init(
        reference: ArtistReference,
        resolver: ArtistUpdatesProviding,
        monitor: ServerAvailabilityMonitor,
        scheduler: AlbumPageScheduling = TaskAlbumPageScheduler(),
    ) {
        self.init(
            reference: reference,
            resolver: resolver,
            availability: monitor.availabilityPublisher.eraseToAnyPublisher(),
            initialAvailability: monitor.availability,
            serverAnswers: monitor.serverAnswerPublisher.eraseToAnyPublisher(),
            scheduler: scheduler,
        )
    }

    @MainActor deinit {
        updateTask?.cancel()
        libraryTask?.cancel()
        retryTimer?.cancel()
        placeholderTimer?.cancel()
    }

    // MARK: - Inputs

    func start() {
        guard !hasStarted else {
            return
        }
        hasStarted = true
        runUpdate(.ifStale)
    }

    /// Pull to refresh: asks the server now, past every cache.
    func refresh() {
        guard updateTask == nil else {
            refreshRequested = true
            return
        }
        runUpdate(.always)
    }

    /// The Try Again button.
    func retry() {
        retryAttempt = 0
        refresh()
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        if !visible {
            cancelRetryTimer()
        } else if retryTimer == nil {
            scheduleRetryIfNeeded()
        }
    }

    func appDidBecomeActive() {
        retryAfterFailure()
    }

    /// The library changed; `change` nil means "unknown, read again".
    func libraryDidChange(_ change: LibraryChange?) {
        guard isRelevant(change) else {
            return
        }
        if updateTask != nil || libraryTask != nil {
            libraryChangePending = true
            return
        }
        readLibraryAgain()
    }

    func beginHolding(_ reason: HoldReason) {
        holdReasons.insert(reason)
    }

    func endHolding(_ reason: HoldReason) {
        guard holdReasons.remove(reason) != nil, holdReasons.isEmpty else {
            return
        }
        publish()
    }

    var isHolding: Bool {
        !holdReasons.isEmpty
    }

    var isUpdating: Bool {
        updateTask != nil
    }

    // MARK: - Updates

    private func runUpdate(_ policy: CatalogRefreshPolicy) {
        guard updateTask == nil else {
            return
        }
        hasStarted = true
        cancelRetryTimer()
        if case let .message(message) = deriveContent() {
            messageBeforeUpdate = message
        } else {
            messageBeforeUpdate = nil
        }
        phase = .refreshing
        updateGeneration += 1
        let generation = updateGeneration
        schedulePlaceholdersIfNeeded()
        let stream = resolver.artistUpdates(for: reference, refresh: policy)
        updateTask = Task { [weak self] in
            for await snapshot in stream {
                self?.receive(snapshot, generation: generation)
            }
            self?.streamDidEnd(generation: generation)
        }
        publish()
    }

    private func receive(_ snapshot: ResolvedArtist, generation: Int) {
        guard generation == updateGeneration, updateTask != nil else {
            return
        }
        artist = snapshot
        if snapshot.hasContent {
            cancelPlaceholderTimer()
        }
        guard let outcome = snapshot.refresh else {
            publish()
            return
        }
        phase = .finished(outcome)
        if case .failed = outcome {
            // Keep counting for the back-off.
        } else {
            retryAttempt = 0
        }
        finishUpdate()
    }

    private func streamDidEnd(generation: Int) {
        guard generation == updateGeneration, updateTask != nil else {
            return
        }
        if phase == .refreshing {
            phase = .finished(.skipped)
        }
        finishUpdate()
    }

    private func finishUpdate() {
        updateTask = nil
        cancelPlaceholderTimer()
        let asksAgain = refreshRequested && phase == .finished(.skipped)
        refreshRequested = false
        if asksAgain {
            libraryChangePending = false
            runUpdate(.always)
            return
        }
        if libraryChangePending, libraryTask == nil {
            libraryChangePending = false
            readLibraryAgain()
        }
        publish()
        scheduleRetryIfNeeded()
        onUpdateEnded?()
    }

    private func readLibraryAgain() {
        let reference = reference
        let resolver = resolver
        libraryTask = Task { [weak self] in
            let snapshot = await resolver.storedArtist(for: reference)
            self?.libraryReadDidFinish(snapshot)
        }
    }

    private func libraryReadDidFinish(_ snapshot: ResolvedArtist) {
        libraryTask = nil
        guard updateTask == nil else {
            libraryChangePending = true
            return
        }
        var merged = snapshot
        merged.refresh = artist.refresh
        artist = merged
        publish()
        if libraryChangePending {
            libraryChangePending = false
            readLibraryAgain()
        } else {
            scheduleRetryIfNeeded()
        }
    }

    private func isRelevant(_ change: LibraryChange?) -> Bool {
        guard let change else {
            return true
        }
        if change.touchesTracks || change.artistKeys.contains(reference.key) {
            return true
        }
        let shownAlbumIDs = Set(artist.ownAlbums.map(\.id) + artist.appearsOn.map(\.id))
        return !change.albumIDs.isDisjoint(with: shownAlbumIDs)
    }

    // MARK: - Recovery

    private func availabilityDidChange(_ value: CatalogAvailability) {
        let previous = liveAvailability
        liveAvailability = value
        publish()
        if value == .available, previous != .available {
            retryAttempt = 0
            retryAfterFailure()
        }
    }

    private func serverDidAnswer() {
        guard retryTimer != nil, updateTask == nil else {
            return
        }
        runUpdate(.ifStale)
    }

    private func retryAfterFailure() {
        guard hasStarted, updateTask == nil, case .finished(.failed) = phase else {
            return
        }
        runUpdate(.ifStale)
    }

    private func scheduleRetryIfNeeded() {
        cancelRetryTimer()
        guard isVisible, updateTask == nil, case let .message(message) = deriveContent(),
              message == .offline || message == .unreachable
        else {
            return
        }
        let delay = Self.retryDelays[min(retryAttempt, Self.retryDelays.count - 1)]
        retryAttempt += 1
        retryTimer = scheduler.schedule(after: delay) { [weak self] in
            self?.retryTimer = nil
            self?.runUpdate(.ifStale)
        }
    }

    private func cancelRetryTimer() {
        retryTimer?.cancel()
        retryTimer = nil
    }

    private func schedulePlaceholdersIfNeeded() {
        cancelPlaceholderTimer()
        placeholdersDue = false
        guard !artist.hasContent else {
            return
        }
        placeholderTimer = scheduler.schedule(after: Self.placeholderDelay) { [weak self] in
            guard let self else {
                return
            }
            placeholderTimer = nil
            placeholdersDue = true
            publish()
        }
    }

    private func cancelPlaceholderTimer() {
        placeholderTimer?.cancel()
        placeholderTimer = nil
    }

    // MARK: - State

    private func publish() {
        guard holdReasons.isEmpty else {
            return
        }
        var shown = artist
        shown.refresh = nil
        shown.availability = liveAvailability
        let next = State(artist: shown, content: deriveContent(), isRefreshing: phase == .refreshing)
        guard next != state else {
            return
        }
        state = next
        onStateChange?(next)
    }

    private func deriveContent() -> Content {
        if artist.hasContent {
            return .items
        }
        if phase == .refreshing {
            if let messageBeforeUpdate, !placeholdersDue || isStillTrue(messageBeforeUpdate) {
                return .message(messageBeforeUpdate)
            }
            return .loading(placeholders: placeholdersDue ? Self.placeholderCount : nil)
        }
        if artist.serverState == .notFound {
            return .message(.notFound)
        }
        switch phase {
        case let .finished(.failed(failedAvailability)):
            return content(afterFailureWith: failedAvailability)
        case .finished(.notFound):
            return .message(.notFound)
        default:
            if liveAvailability == .notConfigured, !artist.isInLibrary, artist.serverArtistIDs.isEmpty {
                return .message(.noServer)
            }
            return .empty
        }
    }

    private func content(afterFailureWith failedAvailability: CatalogAvailability) -> Content {
        let effective = liveAvailability == .offline || liveAvailability == .notConfigured
            ? liveAvailability
            : failedAvailability
        switch effective {
        case .notConfigured:
            return .message(.noServer)
        case .offline:
            return .message(.offline)
        case .unknown:
            return .loading(placeholders: placeholdersDue ? Self.placeholderCount : nil)
        case .unreachable, .available:
            return .message(.unreachable)
        }
    }

    private func isStillTrue(_ message: Message) -> Bool {
        switch message {
        case .offline:
            liveAvailability == .offline
        case .noServer:
            liveAvailability == .notConfigured
        case .unreachable, .notFound:
            true
        }
    }
}
