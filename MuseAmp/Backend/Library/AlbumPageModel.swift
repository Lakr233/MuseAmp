//
//  AlbumPageModel.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Combine
import Foundation
import MuseAmpDatabaseKit

/// Deferred work the page model starts (retries, the placeholder delay).
/// Tests pass a scheduler they fire by hand.
@MainActor
protocol AlbumPageScheduling: AnyObject {
    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AlbumPageTimer
}

/// One scheduled piece of work; `cancel()` stops it if it has not run.
@MainActor
final class AlbumPageTimer {
    private var onCancel: (() -> Void)?

    init(onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
    }

    func cancel() {
        onCancel?()
        onCancel = nil
    }
}

@MainActor
final class TaskAlbumPageScheduler: AlbumPageScheduling {
    func schedule(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AlbumPageTimer {
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(delay, 0) * 1_000_000_000))
            guard !Task.isCancelled else {
                return
            }
            action()
        }
        return AlbumPageTimer { task.cancel() }
    }
}

/// What a page model shows: an album or an artist merged from the library,
/// stored data and the server. It supplies the few rules in which the two
/// pages differ.
nonisolated protocol CatalogPage: Hashable, Sendable {
    associatedtype Reference: Sendable
    /// The opener's hints, before anything is read.
    static func hints(for reference: Reference, availability: CatalogAvailability) -> Self
    var refresh: CatalogRefreshOutcome? { get set }
    var availability: CatalogAvailability { get set }
    var serverState: CatalogEntityState? { get }
    /// There are rows to show, not placeholders or a message.
    var hasRows: Bool { get }
    /// Nothing is known beyond the opener's hints.
    var hasOnlyHints: Bool { get }
    var placeholderCount: Int { get }
    /// Songs on the page that play now.
    var downloadedSongIDs: Set<String> { get }
    func isTouched(by change: LibraryChange, opener: Reference) -> Bool
    /// The reference a library read starts from: the opener with what the
    /// page found since.
    func libraryReference(from opener: Reference) -> Reference
}

/// The values `CatalogPageModel` publishes, and its rules. The model is the
/// album or artist page without its views (UI 4, 7.5 and 8): which state the
/// page is in, when it asks the server again, and when it holds updates
/// back. Merging belongs to `AlbumMerge` and `ArtistMerge`; the model only
/// decides what to show of the merged page and when.
///
/// - One update runs at a time. Triggers that arrive meanwhile are dropped;
///   a library change is applied when the update ends.
/// - With nothing to show after a failure, it retries after 2, 5, 15 and
///   then every 60 seconds while the page is visible, and at once when the
///   network path becomes usable or the app returns to the foreground. Any
///   other server answer runs a waiting retry early.
/// - A message stays up while the page tries again, so a server that keeps
///   failing does not make it blink. Only "You're Offline" gives way to
///   placeholders, when the network is back and the answer is slow.
/// - While the list is touched (dragged, scrolling, a menu or swipe open,
///   VoiceOver inside the rows) nothing is published; the newest state is
///   published when the last touch ends. Two signals pass a hold, because
///   they move nothing: `onDownloadedSongsChange` and `onUpdateEnded`.
/// - A state equal to the one published is not published again.
nonisolated enum CatalogPageTypes {
    enum Message: Hashable {
        case offline
        case unreachable
        case notFound
        case noServer
    }

    enum Content: Hashable {
        /// The page has rows to show.
        case tracks
        /// Nothing to show yet and an update is running. `placeholders` is
        /// nil for the first 300 ms, then the number of rows to fake.
        case loading(placeholders: Int?)
        /// Nothing to show, and why.
        case message(Message)
        /// The album is known to have no rows (an empty server album).
        case empty
    }

    struct State<Page: CatalogPage>: Hashable {
        /// `refresh` is always nil here and `availability` is the live
        /// value, so a refresh that changes nothing publishes nothing.
        var page: Page
        var content: Content
        /// An update with a server step is running (pull to refresh).
        var isRefreshing: Bool
    }

    enum HoldReason: Hashable {
        case scrolling
        case contextMenu
        case swipe
        case accessibilityFocus
    }
}

/// The rules are on `CatalogPageTypes`.
@MainActor
final class CatalogPageModel<Page: CatalogPage> {
    typealias Message = CatalogPageTypes.Message
    typealias Content = CatalogPageTypes.Content
    typealias State = CatalogPageTypes.State<Page>
    typealias HoldReason = CatalogPageTypes.HoldReason

    private enum Phase: Equatable {
        case refreshing
        case finished(CatalogRefreshOutcome)
    }

    static var retryDelays: [TimeInterval] {
        [2, 5, 15, 60]
    }

    static var placeholderDelay: TimeInterval {
        0.3
    }

    let reference: Page.Reference
    private(set) var state: State
    var onStateChange: ((State) -> Void)?
    /// Songs of the page that play now, from the newest data even while
    /// `state` is held back, so a row's download mark is never out of date.
    private(set) var downloadedSongIDs: Set<String> = []
    var onDownloadedSongsChange: (() -> Void)?
    /// Called when an update ends, after its state was published or held.
    /// Ends pull to refresh and Try Again.
    var onUpdateEnded: (() -> Void)?

    private let updates: (Page.Reference, CatalogRefreshPolicy) -> AsyncStream<Page>
    private let readStored: @Sendable (Page.Reference) async -> Page
    private let scheduler: AlbumPageScheduling
    private var page: Page
    private var phase: Phase
    private var liveAvailability: CatalogAvailability
    private var updateTask: Task<Void, Never>?
    /// The user asked for an answer past every cache while an update ran.
    private var refreshRequested = false
    /// What the page said before the running update started.
    private var messageBeforeUpdate: Message?
    /// Tells a finished update's late callbacks from the running one's.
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
        reference: Page.Reference,
        updates: @escaping (Page.Reference, CatalogRefreshPolicy) -> AsyncStream<Page>,
        stored: @escaping @Sendable (Page.Reference) async -> Page,
        availability: AnyPublisher<CatalogAvailability, Never>,
        initialAvailability: CatalogAvailability,
        serverAnswers: AnyPublisher<Void, Never>,
        scheduler: AlbumPageScheduling = TaskAlbumPageScheduler(),
    ) {
        self.reference = reference
        self.updates = updates
        readStored = stored
        self.scheduler = scheduler
        liveAvailability = initialAvailability
        let hints = Page.hints(for: reference, availability: initialAvailability)
        page = hints
        phase = .refreshing
        state = State(page: hints, content: .loading(placeholders: nil), isRefreshing: true)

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
        reference: Page.Reference,
        updates: @escaping (Page.Reference, CatalogRefreshPolicy) -> AsyncStream<Page>,
        stored: @escaping @Sendable (Page.Reference) async -> Page,
        monitor: ServerAvailabilityMonitor,
        scheduler: AlbumPageScheduling = TaskAlbumPageScheduler(),
    ) {
        self.init(
            reference: reference,
            updates: updates,
            stored: stored,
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

    /// Opens the page: library and stored data at once, the server behind
    /// them when the stored copy is stale.
    func start() {
        guard !hasStarted else {
            return
        }
        hasStarted = true
        runUpdate(.ifStale)
    }

    /// Pull to refresh: asks the server now, past every cache. During an
    /// update it waits for that one, and asks again only if the update did
    /// not ask the server itself.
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

    /// Retries run only while the page is visible. Appearing again keeps a
    /// waiting retry and its place in the back-off.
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

    /// An update is running. Unlike `state.isRefreshing`, never held back.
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
        let stream = updates(reference, policy)
        updateTask = Task { [weak self] in
            for await snapshot in stream {
                self?.receive(snapshot, generation: generation)
            }
            self?.streamDidEnd(generation: generation)
        }
        publish()
    }

    /// The snapshot that carries `refresh` is the update's last: the update
    /// ends with it, not when the stream is seen to end a turn later, so a
    /// signal arriving in between finds no update running.
    private func receive(_ snapshot: Page, generation: Int) {
        guard generation == updateGeneration, updateTask != nil else {
            return
        }
        page = snapshot
        if snapshot.hasRows {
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

    /// Ended without a last snapshot (cancelled): nothing changed.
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
            // The next update reads the library itself.
            libraryChangePending = false
            runUpdate(.always)
            return
        }
        // A read still running picks the pending change up when it ends.
        if libraryChangePending, libraryTask == nil {
            libraryChangePending = false
            readLibraryAgain()
        }
        publish()
        scheduleRetryIfNeeded()
        onUpdateEnded?()
    }

    private func readLibraryAgain() {
        let reference = page.libraryReference(from: reference)
        let readStored = readStored
        libraryTask = Task { [weak self] in
            let snapshot = await readStored(reference)
            self?.libraryReadDidFinish(snapshot)
        }
    }

    private func libraryReadDidFinish(_ snapshot: Page) {
        libraryTask = nil
        guard updateTask == nil else {
            // An update started meanwhile and reads the library itself.
            libraryChangePending = true
            return
        }
        var merged = snapshot
        merged.refresh = page.refresh
        page = merged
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
        return page.isTouched(by: change, opener: reference)
    }

    // MARK: - Recovery

    private func availabilityDidChange(_ value: CatalogAvailability) {
        let previous = liveAvailability
        liveAvailability = value
        publish()
        // The path became usable, the server answered someone else, or a
        // server was set up.
        if value == .available, previous != .available {
            retryAttempt = 0
            retryAfterFailure()
        }
    }

    /// Another request got an answer: a retry waiting on its timer runs
    /// now. Only a page with a timer (visible, nothing to show, offline or
    /// unreachable) reacts, so a page whose album keeps failing does not ask
    /// again on every answer the app receives.
    private func serverDidAnswer() {
        guard retryTimer != nil, updateTask == nil else {
            return
        }
        runUpdate(.ifStale)
    }

    /// Runs again when the last update failed: network back, foreground.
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
        guard !page.hasRows else {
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
        let downloaded = page.downloadedSongIDs
        if downloaded != downloadedSongIDs {
            downloadedSongIDs = downloaded
            onDownloadedSongsChange?()
        }
        guard holdReasons.isEmpty else {
            return
        }
        var shown = page
        shown.refresh = nil
        shown.availability = liveAvailability
        let next = State(page: shown, content: deriveContent(), isRefreshing: phase == .refreshing)
        guard next != state else {
            return
        }
        state = next
        onStateChange?(next)
    }

    private func deriveContent() -> Content {
        if page.hasRows {
            return .tracks
        }
        if phase == .refreshing {
            if let messageBeforeUpdate, !placeholdersDue || isStillTrue(messageBeforeUpdate) {
                return .message(messageBeforeUpdate)
            }
            return .loading(placeholders: placeholdersDue ? page.placeholderCount : nil)
        }
        if page.serverState == .notFound {
            return .message(.notFound)
        }
        switch phase {
        case let .finished(.failed(failedAvailability)):
            return content(afterFailureWith: failedAvailability)
        case .finished(.notFound):
            return .message(.notFound)
        default:
            if liveAvailability == .notConfigured, page.hasOnlyHints {
                return .message(.noServer)
            }
            return .empty
        }
    }

    /// The live state wins when it explains more (the network dropped, the
    /// server was removed); otherwise the failure's own.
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
            return .loading(placeholders: placeholdersDue ? page.placeholderCount : nil)
        case .unreachable, .available:
            return .message(.unreachable)
        }
    }

    /// Whether a message still describes the page while it tries again.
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

typealias AlbumPageModel = CatalogPageModel<ResolvedAlbum>

extension CatalogPageModel where Page == ResolvedAlbum {
    nonisolated static var defaultPlaceholderCount: Int {
        10
    }

    nonisolated static var maximumPlaceholderCount: Int {
        50
    }

    convenience init(
        reference: AlbumReference,
        resolver: AlbumUpdatesProviding,
        availability: AnyPublisher<CatalogAvailability, Never>,
        initialAvailability: CatalogAvailability,
        serverAnswers: AnyPublisher<Void, Never>,
        scheduler: AlbumPageScheduling = TaskAlbumPageScheduler(),
    ) {
        self.init(
            reference: reference,
            updates: { resolver.albumUpdates(for: $0, refresh: $1) },
            stored: { await resolver.storedAlbum(for: $0) },
            availability: availability,
            initialAvailability: initialAvailability,
            serverAnswers: serverAnswers,
            scheduler: scheduler,
        )
    }

    convenience init(
        reference: AlbumReference,
        resolver: AlbumUpdatesProviding,
        monitor: ServerAvailabilityMonitor,
        scheduler: AlbumPageScheduling = TaskAlbumPageScheduler(),
    ) {
        self.init(
            reference: reference,
            updates: { resolver.albumUpdates(for: $0, refresh: $1) },
            stored: { await resolver.storedAlbum(for: $0) },
            monitor: monitor,
            scheduler: scheduler,
        )
    }

    /// The reference with the album ID found by the resolver, for opening
    /// the same page from elsewhere.
    var resolvedAlbumID: String? {
        page.albumID
    }
}

extension CatalogPageTypes.State where Page == ResolvedAlbum {
    var album: ResolvedAlbum {
        page
    }
}

nonisolated extension ResolvedAlbum: CatalogPage {
    static func hints(for reference: AlbumReference, availability: CatalogAvailability) -> ResolvedAlbum {
        AlbumMerge.resolve(
            reference: reference,
            albumID: reference.albumID,
            library: nil,
            stored: nil,
            server: nil,
            availability: availability,
            refresh: nil,
        )
    }

    var hasRows: Bool {
        !tracks.isEmpty
    }

    var hasOnlyHints: Bool {
        sources == [.hints]
    }

    var placeholderCount: Int {
        guard let count = serverTrackCount, count > 0 else {
            return AlbumPageModel.defaultPlaceholderCount
        }
        return min(count, AlbumPageModel.maximumPlaceholderCount)
    }

    var downloadedSongIDs: Set<String> {
        Set(tracks.lazy.filter(\.isDownloaded).map(\.songID))
    }

    func isTouched(by change: LibraryChange, opener: AlbumReference) -> Bool {
        if change.isFullReload {
            return true
        }
        if let albumID, change.albumIDs.contains(albumID) {
            return true
        }
        let changed = change.changedTrackIDs
        if let songID = opener.songID, changed.contains(songID) {
            return true
        }
        return tracks.contains { changed.contains($0.songID) }
    }

    func libraryReference(from opener: AlbumReference) -> AlbumReference {
        opener.resolving(albumID: albumID)
    }
}
