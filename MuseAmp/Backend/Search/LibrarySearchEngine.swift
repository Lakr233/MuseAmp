//
//  LibrarySearchEngine.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// Server rows with what is already on the device removed (SEARCH_DESIGN
/// 1.6). A dropped server row's local copy is reported, so the session can
/// list it locally even when it did not match the query itself (critique 8:
/// a download stored as "Unknown Album" is otherwise found nowhere).
nonisolated struct ServerReconciliation: Sendable, Equatable {
    var results: ServerSearchResults
    /// Local songs that dropped server songs duplicated, in server order.
    var localTracks: [AudioTrackRecord]
    /// Local albums that dropped server albums duplicated, in server order.
    var localAlbums: [AlbumGroup]

    init(results: ServerSearchResults, localTracks: [AudioTrackRecord] = [], localAlbums: [AlbumGroup] = []) {
        self.results = results
        self.localTracks = localTracks
        self.localAlbums = localAlbums
    }
}

/// The local half of search: keeps an immutable ``LibrarySearchIndex`` up to
/// date and matches queries against it (SEARCH_DESIGN 4).
///
/// The actor only swaps snapshots and keeps the work queue. Reading,
/// folding and matching run in `@concurrent` functions on a snapshot, so a
/// build never blocks a search and nothing runs on the main actor.
actor LibrarySearchEngine {
    /// Fewer exact hits than this, summed over all local sections whatever
    /// the scope, open the fuzzy tier (SEARCH_DESIGN 3.5).
    static let fuzzyGate = 3
    private static let displayLinesCacheLimit = 256

    /// Yields each time a newer snapshot is in use. One consumer.
    nonisolated let updates: AsyncStream<SearchIndexState>
    private nonisolated let updatesContinuation: AsyncStream<SearchIndexState>.Continuation
    private nonisolated let changeContinuation: AsyncStream<LibraryChange>.Continuation

    private let source: any LibrarySearchSource

    private var index = LibrarySearchIndex.empty {
        didSet { indexGeneration &+= 1 }
    }

    /// Bumped by every snapshot installed, so a search that started on an
    /// older one does not keep the lyric lines it read.
    private var indexGeneration = 0
    private var workTask: Task<Void, Never>?
    private var needsBuild = false
    /// A read failed: the next `prepare()` builds again (SEARCH_DESIGN 4.3).
    private var needsRebuildOnPrepare = false
    private var pending = PendingChange()
    private var metadataWaiters: [CheckedContinuation<Void, Never>] = []
    private var displayLines: [String: LyricsDisplayLines] = [:]
    private var displayLinesOrder: [String] = []

    init(source: any LibrarySearchSource) {
        self.source = source
        let (updates, updatesContinuation) = AsyncStream.makeStream(
            of: SearchIndexState.self,
            bufferingPolicy: .bufferingNewest(8),
        )
        self.updates = updates
        self.updatesContinuation = updatesContinuation
        let (changes, changeContinuation) = AsyncStream.makeStream(of: LibraryChange.self)
        self.changeContinuation = changeContinuation
        // Changes keep their order through the stream; the consumer ends
        // when the engine goes away.
        Task { [weak self] in
            for await change in changes {
                guard let self else {
                    return
                }
                await enqueue(change)
            }
        }
    }

    deinit {
        changeContinuation.finish()
        updatesContinuation.finish()
    }

    var indexState: SearchIndexState {
        index.state
    }

    /// Returns at once; builds the index in the background the first time,
    /// and again after a failed read or `releaseMemory()`.
    func prepare() {
        if index.state == .empty || needsRebuildOnPrepare {
            needsBuild = true
            needsRebuildOnPrepare = false
        }
        startWorkIfNeeded()
    }

    /// Takes one coalesced batch from `DatabaseManager.changes`, in order.
    nonisolated func handle(_ change: LibraryChange) {
        changeContinuation.yield(change)
    }

    /// Local results for `query` in `scope`. Waits for titles and artists
    /// when nothing is in memory yet; lyrics join once read. Throws only
    /// `CancellationError`.
    func search(_ query: SearchQuery, scope: SearchScope) async throws -> LocalSearchResults {
        if index.state == .empty {
            prepare()
            await waitForMetadata()
            try Task.checkCancellation()
        }
        let snapshot = index
        let generation = indexGeneration
        guard snapshot.state != .empty else {
            return .empty
        }
        let outcome = try await Self.search(
            snapshot,
            query: query,
            scope: scope,
            source: source,
            cachedLines: displayLines,
        )
        // Lines read for an older snapshot may predate a change that has
        // since dropped them from the cache.
        if generation == indexGeneration {
            rememberDisplayLines(outcome.loadedLines)
        }
        return outcome.results
    }

    /// For removing server results that are already on the device. Before
    /// the index exists nothing is removed; the session asks again on the
    /// next update.
    func reconcile(_ results: ServerSearchResults) async -> ServerReconciliation {
        let snapshot = index
        guard snapshot.state != .empty, !results.isEmpty else {
            return ServerReconciliation(results: results)
        }
        return await Self.reconcile(results, index: snapshot)
    }

    /// Drops the index; the next `prepare()` or search builds it again.
    /// Ignored while a build or update is running.
    func releaseMemory() {
        guard workTask == nil else {
            return
        }
        index = .empty
        displayLines = [:]
        displayLinesOrder = []
        updatesContinuation.yield(.empty)
    }
}

// MARK: - Work queue

extension LibrarySearchEngine {
    /// Changes collected while the index is busy; applied in one step.
    nonisolated struct PendingChange: Sendable {
        var trackIDs: Set<String> = []
        var albumIDs: Set<String> = []
        var lyricsTrackIDs: Set<String> = []
        /// Artist rows the kit recomputed: a cover or a credit changed.
        var artistKeys: Set<String> = []
        var playlists = false
        var isFullReload = false

        var isEmpty: Bool {
            trackIDs.isEmpty && albumIDs.isEmpty && lyricsTrackIDs.isEmpty && artistKeys.isEmpty
                && !playlists && !isFullReload
        }

        mutating func add(_ change: LibraryChange) {
            trackIDs.formUnion(change.changedTrackIDs)
            albumIDs.formUnion(change.albumIDs)
            artistKeys.formUnion(change.artistKeys)
            lyricsTrackIDs.formUnion(change.lyricsTrackIDs)
            playlists = playlists || !change.playlistIDs.isEmpty
            isFullReload = isFullReload || change.isFullReload
        }
    }
}

private extension LibrarySearchEngine {
    func enqueue(_ change: LibraryChange) {
        // Before the first build nothing is in memory to keep up to date;
        // the build reads the library as it is then.
        guard index.state != .empty || needsBuild || workTask != nil else {
            return
        }
        pending.add(change)
        startWorkIfNeeded()
    }

    func startWorkIfNeeded() {
        guard workTask == nil, needsBuild || !pending.isEmpty else {
            return
        }
        workTask = Task { await self.work() }
    }

    /// Runs builds and updates one at a time, so each starts from the
    /// snapshot the previous one installed.
    func work() async {
        while true {
            if needsBuild || pending.isFullReload {
                needsBuild = false
                // A full build reads everything; earlier changes are in it.
                pending = PendingChange()
                await build()
            } else if !pending.isEmpty {
                let change = pending
                pending = PendingChange()
                // After a failed build there is nothing to update; the next
                // build reads the library as it is then.
                if index.state != .empty {
                    await update(change)
                }
            } else {
                break
            }
        }
        workTask = nil
        resumeMetadataWaiters()
    }

    /// Metadata first, so search can answer, then lyrics. A snapshot that
    /// already has lyrics stays in use until the new one has them too
    /// (SEARCH_DESIGN 4.3), so a rebuild never hides lyrics results.
    func build() async {
        let begin = Date()
        let metadata: LibrarySearchIndex
        do {
            metadata = try await Self.loadMetadata(source: source)
        } catch {
            AppLog.error(self, "index build failed, keeping the last snapshot error=\(error)")
            needsRebuildOnPrepare = true
            resumeMetadataWaiters()
            return
        }
        if index.state != .ready {
            index = metadata
            displayLines = [:]
            displayLinesOrder = []
            updatesContinuation.yield(.metadataReady)
        }
        resumeMetadataWaiters()
        let metadataTime = Date().timeIntervalSince(begin)

        let withLyrics = await Self.loadLyrics(into: metadata, source: source)
        index = withLyrics
        displayLines = [:]
        displayLinesOrder = []
        updatesContinuation.yield(.ready)
        let lyricCount = withLyrics.tracks.count(where: { $0.lyrics != nil })
        AppLog.info(
            self,
            "index built tracks=\(withLyrics.tracks.count) albums=\(withLyrics.albums.count) playlists=\(withLyrics.playlists.count) lyrics=\(lyricCount) metadataMs=\(Int(metadataTime * 1000)) totalMs=\(Int(Date().timeIntervalSince(begin) * 1000))",
        )
    }

    func update(_ change: PendingChange) async {
        let snapshot = index
        do {
            let update = try await Self.readUpdate(change, snapshot: snapshot, source: source)
            index = await Self.apply(update, to: snapshot)
        } catch {
            // Keep what is shown; the next appearance builds again.
            AppLog.error(self, "index update failed, will rebuild on next prepare error=\(error)")
            needsRebuildOnPrepare = true
            return
        }
        forgetDisplayLines(for: change.trackIDs.union(change.lyricsTrackIDs))
        updatesContinuation.yield(index.state)
    }

    func waitForMetadata() async {
        guard index.state == .empty, workTask != nil else {
            return
        }
        await withCheckedContinuation { continuation in
            metadataWaiters.append(continuation)
        }
    }

    func resumeMetadataWaiters() {
        let waiters = metadataWaiters
        metadataWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    func rememberDisplayLines(_ loaded: [String: LyricsDisplayLines]) {
        for (trackID, lines) in loaded where displayLines.updateValue(lines, forKey: trackID) == nil {
            displayLinesOrder.append(trackID)
        }
        let overflow = displayLinesOrder.count - Self.displayLinesCacheLimit
        if overflow > 0 {
            for trackID in displayLinesOrder.prefix(overflow) {
                displayLines[trackID] = nil
            }
            displayLinesOrder.removeFirst(overflow)
        }
    }

    func forgetDisplayLines(for trackIDs: Set<String>) {
        guard !trackIDs.isEmpty, !displayLines.isEmpty else {
            return
        }
        for trackID in trackIDs {
            displayLines[trackID] = nil
        }
        displayLinesOrder.removeAll { trackIDs.contains($0) }
    }
}

// MARK: - Reading the library

extension LibrarySearchEngine {
    @concurrent
    nonisolated static func loadMetadata(source: any LibrarySearchSource) async throws -> LibrarySearchIndex {
        // Warm the folding table off the main actor (about 40 ms, once).
        _ = SearchCharacterTable.values
        let tracks = try source.allTracks()
        let albums = try source.albums()
        let artists = try source.artists()
        let playlists = try source.playlists()
        return LibrarySearchIndex.build(
            tracks: tracks,
            albums: albums,
            artists: artists,
            playlists: playlists,
        )
    }

    /// Reads, parses and folds the lyrics of every track that has some, in
    /// parallel chunks.
    @concurrent
    nonisolated static func loadLyrics(into index: LibrarySearchIndex, source: any LibrarySearchSource) async -> LibrarySearchIndex {
        let trackIDs = index.tracks.map(\.record.trackID)
        let withLyrics = Array(source.trackIDsWithLyrics(among: trackIDs)).sorted()
        let chunks = chunkRanges(count: withLyrics.count, minimumChunk: 256)
        let folded = await withTaskGroup(of: [String: FoldedLines].self) { group in
            for range in chunks {
                group.addTask {
                    var part: [String: FoldedLines] = [:]
                    for trackID in withLyrics[range] {
                        if let lines = foldedLyrics(source.lyrics(for: trackID)) {
                            part[trackID] = lines
                        }
                    }
                    return part
                }
            }
            var all: [String: FoldedLines] = [:]
            all.reserveCapacity(withLyrics.count)
            for await part in group {
                all.merge(part) { first, _ in first }
            }
            return all
        }
        return index.withLyrics(folded)
    }

    /// Re-reads what a batch touched. Track IDs that no longer exist are
    /// deletions; albums are re-read for every album a changed track left
    /// or joined.
    @concurrent
    nonisolated static func readUpdate(
        _ change: PendingChange,
        snapshot: LibrarySearchIndex,
        source: any LibrarySearchSource,
    ) async throws -> LibrarySearchIndex.Update {
        var update = LibrarySearchIndex.Update()
        var albumIDs = change.albumIDs
        if !change.trackIDs.isEmpty {
            let rows = try source.tracks(byIDs: change.trackIDs)
            for trackID in change.trackIDs.sorted() {
                if let previous = snapshot.track(withID: trackID) {
                    albumIDs.insert(previous.record.albumID)
                }
                if let row = rows[trackID] {
                    update.upsertedTracks.append(row)
                    albumIDs.insert(row.albumID)
                } else {
                    update.deletedTrackIDs.insert(trackID)
                }
            }
        }
        if !albumIDs.isEmpty {
            let albums = try source.albums(byIDs: albumIDs)
            for albumID in albumIDs {
                update.albums[albumID] = .some(albums[albumID])
            }
        }
        if change.playlists {
            update.playlists = try source.playlists()
        }
        // Any track change can add, remove or recount an artist; the rows
        // are few, so all of them are read again.
        if !change.trackIDs.isEmpty || !change.artistKeys.isEmpty {
            update.artists = try source.artists()
        }
        if snapshot.hasLyrics {
            // New and re-ingested songs may bring lyrics of their own.
            let lyricsIDs = change.lyricsTrackIDs
                .union(update.upsertedTracks.map(\.trackID))
                .subtracting(update.deletedTrackIDs)
            for trackID in lyricsIDs {
                update.lyrics[trackID] = .some(foldedLyrics(source.lyrics(for: trackID)))
            }
        }
        return update
    }

    @concurrent
    nonisolated static func apply(_ update: LibrarySearchIndex.Update, to snapshot: LibrarySearchIndex) async -> LibrarySearchIndex {
        snapshot.applying(update)
    }

    /// The folded form of the lines Now Playing shows, in timeline order.
    nonisolated static func foldedLyrics(_ lyrics: String?) -> FoldedLines? {
        let lines = LyricsSnippetBuilder.displayLines(fromLyrics: lyrics)
        guard !lines.texts.isEmpty else {
            return nil
        }
        let folded = SearchTextFolder.foldLines(lines.texts)
        return folded.units.isEmpty ? nil : folded
    }

    /// Splits `count` items into at most one chunk per core, each at least
    /// `minimumChunk` long.
    nonisolated static func chunkRanges(count: Int, minimumChunk: Int) -> [Range<Int>] {
        guard count > 0 else {
            return []
        }
        let cores = max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        let chunkCount = max(1, min(cores, count / max(1, minimumChunk)))
        let size = (count + chunkCount - 1) / chunkCount
        return stride(from: 0, to: count, by: size).map { $0 ..< min($0 + size, count) }
    }
}

// MARK: - Server duplicates

extension LibrarySearchEngine {
    /// SEARCH_DESIGN 1.6, checked against the whole library:
    /// - Song: same ID as a local track, or same folded title and artist
    ///   with a duration within 2 seconds.
    /// - Album: same ID, or same folded title and album artist while the
    ///   local album has at least as many tracks as the server's.
    /// - Artist: same identity key (DATA 9), when artists are indexed.
    @concurrent
    nonisolated static func reconcile(_ results: ServerSearchResults, index: LibrarySearchIndex) async -> ServerReconciliation {
        var reconciliation = ServerReconciliation(results: ServerSearchResults())
        var promotedTrackIDs: Set<String> = []
        var promotedAlbumIDs: Set<String> = []

        for song in results.songs {
            guard let local = localDuplicate(of: song, in: index) else {
                reconciliation.results.songs.append(song)
                continue
            }
            if promotedTrackIDs.insert(local.trackID).inserted {
                reconciliation.localTracks.append(local)
            }
        }
        for album in results.albums {
            guard let local = localDuplicate(of: album, in: index) else {
                reconciliation.results.albums.append(album)
                continue
            }
            if promotedAlbumIDs.insert(local.albumID).inserted {
                reconciliation.localAlbums.append(local)
            }
        }
        reconciliation.results.artists = results.artists.filter { artist in
            !index.artistKeys.contains(ArtistIdentity.key(for: artist.attributes.name))
        }
        return reconciliation
    }

    nonisolated static func localDuplicate(of song: CatalogSong, in index: LibrarySearchIndex) -> AudioTrackRecord? {
        if let track = index.track(withID: song.id) {
            return track.record
        }
        guard let millis = song.attributes.durationInMillis, millis > 0 else {
            return nil
        }
        let key = LibrarySearchIndex.SongKey(
            title: SearchTextFolder.fold(song.attributes.name),
            artist: SearchTextFolder.fold(song.attributes.artistName),
        )
        let seconds = Double(millis) / 1000
        return index.songKeys[key]?
            .lazy
            .map { index.tracks[$0].record }
            .first { abs($0.durationSeconds - seconds) <= 2 }
    }

    nonisolated static func localDuplicate(of album: CatalogAlbum, in index: LibrarySearchIndex) -> AlbumGroup? {
        if let position = index.albumPositions[album.id] {
            return index.albums[position].group
        }
        guard let serverCount = album.attributes.trackCount, serverCount > 0 else {
            return nil
        }
        let key = LibrarySearchIndex.SongKey(
            title: SearchTextFolder.fold(album.attributes.name),
            artist: SearchTextFolder.fold(album.attributes.artistName),
        )
        return index.albumKeys[key]?
            .lazy
            .map { index.albums[$0].group }
            .first { $0.trackCount >= serverCount }
    }
}
