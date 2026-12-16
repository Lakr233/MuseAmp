//
//  CatalogMetadataCache.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

/// Server metadata (albums, songs, artists) stored on disk so pages open
/// offline and show stored data at once while a refresh runs behind them.
///
/// - Its own file next to the library databases, never the state database:
///   it holds nothing a refresh cannot bring back. A damaged, unreadable or
///   unknown-version file is deleted and recreated; that costs a refresh.
/// - Every row belongs to one `CatalogServerKey`; servers never mix.
/// - Covers are cover art IDs. No URL, user name or token is stored.
/// - Opened on first use, off the main thread. Each store is one
///   transaction; the actor serializes callers.
public actor CatalogMetadataCache {
    static let schemaVersion = 1
    static let metaTableName = "cache_meta"
    private static let reopenDelay: TimeInterval = 60
    private static let serverNoteInterval: TimeInterval = 60
    private static let fileSizeCheckInterval = 50

    public nonisolated let databaseURL: URL
    let limits: CatalogCacheLimits
    let logger: DatabaseLogger
    let protectedIDsProvider: @Sendable () async -> CatalogProtectedIDs?
    let clock: @Sendable () -> Date
    let automaticEviction: Bool

    private var database: WCDBSwift.Database?
    private var openFailedAt: Date?
    var counts = CatalogRowCounts()
    var folding: CatalogSearchTextFolding?
    /// When each server's `catalog_servers` row was last written, so busy
    /// writers do not rewrite it every time. Cleared whenever that row may be
    /// gone (server deleted, file reset), or the row would stay missing.
    var serverNotedAt: [String: Date] = [:]
    /// When each server was removed in this process (sign-out). An answer
    /// to a request that started before then is dropped, so a request still
    /// in flight at sign-out cannot store that account's metadata again.
    var removedAt: [String: Date] = [:]
    private var writesSinceSizeCheck = 0
    private var evictionPending = false
    var lastEvictionAt: Date = .distantPast
    private static let automaticEvictionInterval: TimeInterval = 300

    /// - Parameters:
    ///   - protectedIDs: albums and songs never removed for age or size
    ///     (the local library and playlists). Returning nil skips those
    ///     removals for that pass.
    ///   - automaticEviction: run eviction after a write crosses a cap and
    ///     once shortly after the file is first opened. Tests turn it off.
    public init(
        databaseURL: URL,
        limits: CatalogCacheLimits = CatalogCacheLimits(),
        logSink: LogSink? = nil,
        automaticEviction: Bool = true,
        clock: @escaping @Sendable () -> Date = { Date() },
        protectedIDs: @escaping @Sendable () async -> CatalogProtectedIDs?,
    ) {
        self.databaseURL = databaseURL
        self.limits = limits
        logger = DatabaseLogger(sink: logSink)
        self.automaticEviction = automaticEviction
        self.clock = clock
        protectedIDsProvider = protectedIDs
    }

    /// Sets the folding used for stored search text, and folds rows written
    /// before it was set or with another version.
    public func configureSearchText(_ folding: CatalogSearchTextFolding) {
        self.folding = folding
        refoldSearchText()
    }

    // MARK: - Reads

    public func album(id: String, server: CatalogServerKey) -> CatalogCachedAlbum? {
        albums(ids: [id], server: server)[id]
    }

    public func albums(ids: some Collection<String>, server: CatalogServerKey) -> [String: CatalogCachedAlbum] {
        withDatabase("albums(ids:)", fallback: [:]) { db in
            let rows: [CatalogAlbumRow] = try fetch(db, ids: ids, column: CatalogAlbumRow.Properties.albumID.asProperty(), server: server)
            try touch(db, rows: rows, server: server)
            return try cachedAlbums(rows, db: db, server: server).reduce(into: [:]) { $0[$1.record.albumID] = $1 }
        }
    }

    /// Albums credited to this artist key (the whole credit or one of its
    /// main credits), newest first. Lets a server artist found offline open
    /// with the albums search or pages stored before.
    public func albums(artistKey: String, server: CatalogServerKey) -> [CatalogCachedAlbum] {
        guard !artistKey.isEmpty else {
            return []
        }
        return withDatabase("albums(artistKey:)", fallback: []) { db in
            let keyRows: [CatalogAlbumArtistKeyRow] = try db.getObjects(
                fromTable: CatalogAlbumArtistKeyRow.tableName,
                where: CatalogAlbumArtistKeyRow.Properties.serverKey == server.rawValue
                    && CatalogAlbumArtistKeyRow.Properties.artistKey == artistKey,
            )
            let rows: [CatalogAlbumRow] = try fetch(
                db,
                ids: keyRows.map(\.albumID),
                column: CatalogAlbumRow.Properties.albumID.asProperty(),
                server: server,
            )
            return try cachedAlbums(rows, db: db, server: server).sorted {
                ($0.record.year ?? 0, $1.record.title) > ($1.record.year ?? 0, $0.record.title)
            }
        }
    }

    /// The album with the stored songs of its track list, in one read.
    ///
    /// An album known only from search answers or song pages has no track
    /// list; the stored songs that name it stand in for one, in disc and
    /// track order, and fill an empty title, artist and cover. So such an
    /// album still opens offline with rows and its artist.
    public func storedAlbum(id: String, server: CatalogServerKey) -> CatalogStoredAlbum? {
        withDatabase("storedAlbum", fallback: nil) { db in
            let rows: [CatalogAlbumRow] = try fetch(db, ids: [id], column: CatalogAlbumRow.Properties.albumID.asProperty(), server: server)
            let album = try cachedAlbums(rows, db: db, server: server).first
            let usesOwnList = album.map { !$0.trackIDs.isEmpty || $0.state == .notFound } ?? false
            let songRows: [CatalogSongRow] = if let album, usesOwnList {
                try fetch(db, ids: album.trackIDs, column: CatalogSongRow.Properties.songID.asProperty(), server: server)
            } else {
                try db.getObjects(
                    fromTable: CatalogSongRow.tableName,
                    where: CatalogSongRow.Properties.serverKey == server.rawValue
                        && CatalogSongRow.Properties.albumID == id
                        && CatalogSongRow.Properties.state == CatalogEntityState.present.rawValue,
                )
            }
            try touch(db, rows: rows, server: server)
            try touch(db, rows: songRows, server: server)
            let songs = songRows.compactMap(cachedSong).reduce(into: [String: CatalogCachedSong]()) { $0[$1.record.songID] = $1 }
            if let album, usesOwnList {
                return CatalogStoredAlbum(album: album, songs: songs)
            }
            guard album != nil || !songs.isEmpty else {
                return nil
            }
            let ordered = songs.values.map(\.record).sorted {
                ($0.discNumber ?? 1, $0.trackNumber ?? .max, $0.songID) < ($1.discNumber ?? 1, $1.trackNumber ?? .max, $1.songID)
            }
            var record = album?.record ?? CatalogAlbumRecord(albumID: id, title: "", artistName: "")
            if record.title.isEmpty {
                record.title = ordered.lazy.compactMap { $0.albumTitle?.nilIfEmpty }.first ?? ""
            }
            if record.artistName.isEmpty {
                record.artistName = AlbumArtistResolver.albumArtistName(albumArtistNames: [], artistNames: ordered.map(\.artistName)) ?? ""
            }
            record.coverArtID = record.coverArtID ?? ordered.lazy.compactMap(\.coverArtID).first
            let standIn = CatalogCachedAlbum(
                record: record,
                artistKey: ArtistIdentity.key(for: record.artistName),
                trackIDs: ordered.map(\.songID),
                completeness: album?.completeness ?? .stub,
                state: album?.state ?? .present,
                fetchedAt: album?.fetchedAt,
            )
            return CatalogStoredAlbum(album: standIn, songs: songs)
        }
    }

    public func song(id: String, server: CatalogServerKey) -> CatalogCachedSong? {
        songs(ids: [id], server: server)[id]
    }

    public func songs(ids: some Collection<String>, server: CatalogServerKey) -> [String: CatalogCachedSong] {
        withDatabase("songs(ids:)", fallback: [:]) { db in
            let rows: [CatalogSongRow] = try fetch(db, ids: ids, column: CatalogSongRow.Properties.songID.asProperty(), server: server)
            try touch(db, rows: rows, server: server)
            return rows.compactMap(cachedSong).reduce(into: [:]) { $0[$1.record.songID] = $1 }
        }
    }

    public func artist(id: String, server: CatalogServerKey) -> CatalogCachedArtist? {
        withDatabase("artist(id:)", fallback: nil) { db in
            let rows: [CatalogArtistRow] = try fetch(db, ids: [id], column: CatalogArtistRow.Properties.artistID.asProperty(), server: server)
            try touch(db, rows: rows, server: server)
            return try cachedArtists(rows, db: db, server: server).first
        }
    }

    /// The artist with the stored rows of its album list, in one read.
    public func storedArtist(id: String, server: CatalogServerKey) -> CatalogStoredArtist? {
        withDatabase("storedArtist", fallback: nil) { db in
            let rows: [CatalogArtistRow] = try fetch(db, ids: [id], column: CatalogArtistRow.Properties.artistID.asProperty(), server: server)
            guard let artist = try cachedArtists(rows, db: db, server: server).first else {
                return nil
            }
            let albumRows: [CatalogAlbumRow] = try fetch(db, ids: artist.albumIDs, column: CatalogAlbumRow.Properties.albumID.asProperty(), server: server)
            try touch(db, rows: rows, server: server)
            let albums = try cachedAlbums(albumRows, db: db, server: server)
                .reduce(into: [String: CatalogCachedAlbum]()) { $0[$1.record.albumID] = $1 }
            return CatalogStoredArtist(artist: artist, albums: albums)
        }
    }

    /// Server artists stored under this identity key (one artist may have
    /// several IDs on one server).
    public func artists(artistKey: String, server: CatalogServerKey) -> [CatalogCachedArtist] {
        guard !artistKey.isEmpty else {
            return []
        }
        return withDatabase("artists(artistKey:)", fallback: []) { db in
            let rows: [CatalogArtistRow] = try db.getObjects(
                fromTable: CatalogArtistRow.tableName,
                where: CatalogArtistRow.Properties.serverKey == server.rawValue
                    && CatalogArtistRow.Properties.artistKey == artistKey,
            )
            return try cachedArtists(rows, db: db, server: server)
        }
    }

    /// Stored songs, albums and artists of this server whose search text
    /// contains every term, most recently used first. `terms` must be folded
    /// with the folding passed to `configureSearchText`; without one nothing
    /// matches. Rows the server reported as not found are left out.
    public func searchCandidates(terms: [String], server: CatalogServerKey, limitPerKind: Int) -> CatalogSearchCandidates {
        var seen = Set<String>()
        let terms = terms.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !terms.isEmpty, limitPerKind > 0 else {
            return CatalogSearchCandidates()
        }
        return withDatabase("searchCandidates", fallback: CatalogSearchCandidates()) { db in
            func matching(_ searchText: Property, _ serverKey: Property, _ state: Property) -> WCDBSwift.Expression {
                terms.reduce(serverKey == server.rawValue && state == CatalogEntityState.present.rawValue) { condition, term in
                    condition && WCDBSwift.Expression.function("instr").arguments(searchText, term) > 0
                }
            }
            let songRows: [CatalogSongRow] = try db.getObjects(
                fromTable: CatalogSongRow.tableName,
                where: matching(CatalogSongRow.Properties.searchText.asProperty(), CatalogSongRow.Properties.serverKey.asProperty(), CatalogSongRow.Properties.state.asProperty()),
                orderBy: [CatalogSongRow.Properties.accessedAt.order(.descending)],
                limit: limitPerKind,
            )
            let albumRows: [CatalogAlbumRow] = try db.getObjects(
                fromTable: CatalogAlbumRow.tableName,
                where: matching(CatalogAlbumRow.Properties.searchText.asProperty(), CatalogAlbumRow.Properties.serverKey.asProperty(), CatalogAlbumRow.Properties.state.asProperty()),
                orderBy: [CatalogAlbumRow.Properties.accessedAt.order(.descending)],
                limit: limitPerKind,
            )
            let artistRows: [CatalogArtistRow] = try db.getObjects(
                fromTable: CatalogArtistRow.tableName,
                where: matching(CatalogArtistRow.Properties.searchText.asProperty(), CatalogArtistRow.Properties.serverKey.asProperty(), CatalogArtistRow.Properties.state.asProperty()),
                orderBy: [CatalogArtistRow.Properties.accessedAt.order(.descending)],
                limit: limitPerKind,
            )
            return try CatalogSearchCandidates(
                songs: songRows.compactMap(cachedSong),
                albums: cachedAlbums(albumRows, db: db, server: server),
                artists: cachedArtists(artistRows, db: db, server: server),
            )
        }
    }

    // MARK: - Database access

    /// Runs `body` on the open database. A damaged file is deleted and
    /// recreated; any failure returns `fallback`, so a read failure is a
    /// miss and never an error the page has to handle.
    func withDatabase<T>(_ operation: String, fallback: T, _ body: (WCDBSwift.Database) throws -> T) -> T {
        guard let db = openDatabase() else {
            return fallback
        }
        do {
            return try body(db)
        } catch {
            logger.error("CatalogMetadataCache", "\(operation) failed error=\(error)")
            if Self.isDamage(error) || db.isAlreadyCorrupted() {
                resetFiles(reason: "\(operation) found a damaged file")
            }
            return fallback
        }
    }

    /// Like `withDatabase`, for writes: after resetting a damaged file the
    /// write runs once more, into the new file.
    func withWritableDatabase(_ operation: String, _ body: (WCDBSwift.Database) throws -> CatalogWriteResult) -> CatalogWriteResult {
        for attempt in 0 ..< 2 {
            guard let db = openDatabase() else {
                return .unavailable
            }
            do {
                let result = try body(db)
                if result == .written {
                    noteWrite()
                }
                return result
            } catch {
                logger.error("CatalogMetadataCache", "\(operation) failed attempt=\(attempt) error=\(error)")
                guard Self.isDamage(error) || db.isAlreadyCorrupted() else {
                    return .unavailable
                }
                resetFiles(reason: "\(operation) found a damaged file")
            }
        }
        return .unavailable
    }

    private func openDatabase() -> WCDBSwift.Database? {
        if let database {
            return database
        }
        if let openFailedAt, clock().timeIntervalSince(openFailedAt) < Self.reopenDelay {
            return nil
        }
        do {
            database = try open()
        } catch {
            logger.error("CatalogMetadataCache", "open failed, recreating the file error=\(error)")
            resetFiles(reason: "open failed")
            do {
                database = try open()
            } catch {
                logger.critical("CatalogMetadataCache", "open failed after recreating error=\(error)")
                openFailedAt = clock()
                return nil
            }
        }
        openFailedAt = nil
        scheduleEvictionIfNeeded(force: true)
        return database
    }

    /// WCDB builds a table's column bindings on first use without a lock;
    /// two caches opening at once (tests) produced every constraint twice.
    private static let openLock = NSLock()

    private func open() throws -> WCDBSwift.Database {
        try Self.openLock.withLock { try openLocked() }
    }

    private func openLocked() throws -> WCDBSwift.Database {
        let directory = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let isNew = !FileManager.default.fileExists(atPath: databaseURL.path)
        let db = WCDBSwift.Database(at: databaseURL.path)
        if isNew {
            db.enableAutoVacuum(incremental: true)
        }
        do {
            try db.create(table: Self.metaTableName, of: MetaRow.self)
            let version = try db.metaInt(in: Self.metaTableName, for: "schema_version")
            if let version, version != Self.schemaVersion {
                throw CatalogCacheFileError.unsupportedVersion(version)
            }
            try db.create(table: CatalogAlbumRow.tableName, of: CatalogAlbumRow.self)
            try db.create(table: CatalogAlbumTrackRow.tableName, of: CatalogAlbumTrackRow.self)
            try db.create(table: CatalogAlbumArtistKeyRow.tableName, of: CatalogAlbumArtistKeyRow.self)
            try db.create(table: CatalogSongRow.tableName, of: CatalogSongRow.self)
            try db.create(table: CatalogArtistRow.tableName, of: CatalogArtistRow.self)
            try db.create(table: CatalogArtistAlbumRow.tableName, of: CatalogArtistAlbumRow.self)
            try db.create(table: CatalogServerRow.tableName, of: CatalogServerRow.self)
            if version == nil {
                try db.setMetaValue(String(Self.schemaVersion), in: Self.metaTableName, for: "schema_version")
                try db.setMetaValue(String(clock().timeIntervalSince1970), in: Self.metaTableName, for: "created_at")
            }
            counts = try CatalogRowCounts.read(from: db)
        } catch {
            db.close()
            throw error
        }
        logger.info("CatalogMetadataCache", "opened albums=\(counts.albums) songs=\(counts.songs) artists=\(counts.artists) new=\(isNew)")
        return db
    }

    /// Deletes the cache file and everything WCDB keeps next to it. The next
    /// call opens a new, empty file.
    func resetFiles(reason: String) {
        logger.warning("CatalogMetadataCache", "resetting cache file reason=\(reason)")
        let db = database ?? WCDBSwift.Database(at: databaseURL.path)
        database = nil
        counts = CatalogRowCounts()
        serverNotedAt = [:]
        db.close()
        do {
            try db.removeFiles()
        } catch {
            logger.error("CatalogMetadataCache", "removeFiles failed error=\(error)")
        }
        let directory = databaseURL.deletingLastPathComponent()
        let prefix = databaseURL.lastPathComponent
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in leftovers where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    static func isDamage(_ error: Error) -> Bool {
        if error is CatalogCacheFileError {
            return true
        }
        guard let error = error as? WCDBError else {
            return false
        }
        return error.code == .Corrupt || error.code == .NotADatabase
    }

    // MARK: - Write bookkeeping

    /// True when `server` was removed (sign-out) after this request started.
    func wasRemoved(_ server: CatalogServerKey, after requestedAt: Date) -> Bool {
        guard let removed = removedAt[server.rawValue] else {
            return false
        }
        return requestedAt.timeIntervalSince(removed) <= 0
    }

    func noteServer(_ server: CatalogServerKey, db: WCDBSwift.Database) throws {
        let now = clock()
        if let notedAt = serverNotedAt[server.rawValue], now.timeIntervalSince(notedAt) < Self.serverNoteInterval {
            return
        }
        let isNew: Bool = try db.getObject(
            fromTable: CatalogServerRow.tableName,
            where: CatalogServerRow.Properties.serverKey == server.rawValue,
        ) as CatalogServerRow? == nil
        try db.insertOrReplace(
            CatalogServerRow(serverKey: server.rawValue, lastUsedAt: now.timeIntervalSince1970),
            intoTable: CatalogServerRow.tableName,
        )
        serverNotedAt[server.rawValue] = now
        if isNew {
            counts.servers += 1
        }
    }

    private func noteWrite() {
        writesSinceSizeCheck += 1
        let overFileSize: Bool
        if writesSinceSizeCheck >= Self.fileSizeCheckInterval {
            writesSinceSizeCheck = 0
            overFileSize = fileSize() > limits.maximumFileBytes
        } else {
            overFileSize = false
        }
        if overFileSize || counts.exceeds(limits) {
            scheduleEvictionIfNeeded(force: false)
        }
    }

    func fileSize() -> UInt64 {
        let directory = databaseURL.deletingLastPathComponent()
        let prefix = databaseURL.lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) }.reduce(UInt64(0)) { total, name in
            let path = directory.appendingPathComponent(name).path
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.uint64Value ?? 0
            return total + size
        }
    }

    /// Eviction runs on its own task, after the write that crossed a cap
    /// (or shortly after opening), so writers never wait for it.
    private func scheduleEvictionIfNeeded(force: Bool) {
        guard automaticEviction, !evictionPending else {
            return
        }
        // Protected rows alone can keep a table over its cap; do not run a
        // pass after every write then.
        let recentlyEvicted = clock().timeIntervalSince(lastEvictionAt) < Self.automaticEvictionInterval
        guard force || !recentlyEvicted else {
            return
        }
        evictionPending = true
        let delay: UInt64 = force ? 30_000_000_000 : 0
        Task.detached(priority: .utility) { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            await self?.runScheduledEviction()
        }
    }

    private func runScheduledEviction() async {
        evictionPending = false
        await evictIfNeeded()
    }

    // MARK: - Row helpers

    func fetch<Row: TableDecodable & CatalogServerScopedRow>(
        _ db: WCDBSwift.Database,
        ids: some Collection<String>,
        column: Property,
        server: CatalogServerKey,
    ) throws -> [Row] {
        var rows: [Row] = []
        for chunk in QueryChunking.chunks(of: ids.filter { !$0.isEmpty }) {
            let found: [Row] = try db.getObjects(
                fromTable: Row.tableName,
                where: Row.serverKeyProperty == server.rawValue && column.in(chunk),
            )
            rows.append(contentsOf: found)
        }
        return rows.filter { !isExpiredNotFound(state: $0.stateValue, fetchedAt: $0.fetchedAtValue) }
    }

    /// Rewrites `accessed_at` for rows read now, at most once per
    /// `accessTouchInterval`.
    func touch<Row: CatalogServerScopedRow>(_ db: WCDBSwift.Database, rows: [Row], server: CatalogServerKey) throws {
        let now = clock().timeIntervalSince1970
        let stale = rows.filter { now - $0.accessedAtValue > limits.accessTouchInterval }.map(\.idValue)
        for chunk in QueryChunking.chunks(of: stale) {
            try db.update(
                table: Row.tableName,
                on: Row.accessedAtProperty,
                with: now,
                where: Row.serverKeyProperty == server.rawValue && Row.idProperty.in(chunk),
            )
        }
    }

    func isExpiredNotFound(state: Int, fetchedAt: Double?) -> Bool {
        guard state == CatalogEntityState.notFound.rawValue else {
            return false
        }
        let fetchedAt = fetchedAt ?? 0
        return clock().timeIntervalSince1970 - fetchedAt > limits.notFoundRetention
    }

    func cachedSong(_ row: CatalogSongRow) -> CatalogCachedSong? {
        CatalogCachedSong(
            record: row.record,
            artistKey: row.artistKey,
            completeness: row.fetchedAt == nil ? .stub : .complete,
            state: CatalogEntityState(rawValue: row.state) ?? .present,
            fetchedAt: row.fetchedAt.catalogDate,
        )
    }

    /// Albums with their track lists. A list position whose song row is gone
    /// is skipped, and the album then counts as partial so it is refreshed.
    func cachedAlbums(_ rows: [CatalogAlbumRow], db: WCDBSwift.Database, server: CatalogServerKey) throws -> [CatalogCachedAlbum] {
        guard !rows.isEmpty else {
            return []
        }
        var lists: [String: [CatalogAlbumTrackRow]] = [:]
        for chunk in QueryChunking.chunks(of: rows.map(\.albumID)) {
            let found: [CatalogAlbumTrackRow] = try db.getObjects(
                fromTable: CatalogAlbumTrackRow.tableName,
                where: CatalogAlbumTrackRow.Properties.serverKey == server.rawValue
                    && CatalogAlbumTrackRow.Properties.albumID.in(chunk),
            )
            for row in found {
                lists[row.albumID, default: []].append(row)
            }
        }
        let storedSongIDs = try existingIDs(
            db,
            ids: lists.values.flatMap { $0.map(\.songID) },
            table: CatalogSongRow.tableName,
            column: CatalogSongRow.Properties.songID.asProperty(),
            serverColumn: CatalogSongRow.Properties.serverKey.asProperty(),
            server: server,
        )
        return rows.map { row in
            let listed = (lists[row.albumID] ?? []).sorted { $0.position < $1.position }.map(\.songID)
            let trackIDs = listed.filter { storedSongIDs.contains($0) }
            let completeness: CatalogCompleteness = if row.isComplete, trackIDs.count == listed.count {
                .complete
            } else if !trackIDs.isEmpty || row.fetchedAt != nil {
                .partial
            } else {
                .stub
            }
            return CatalogCachedAlbum(
                record: row.record,
                artistKey: row.artistKey,
                trackIDs: trackIDs,
                completeness: completeness,
                state: CatalogEntityState(rawValue: row.state) ?? .present,
                fetchedAt: row.fetchedAt.catalogDate,
            )
        }
    }

    func cachedArtists(_ rows: [CatalogArtistRow], db: WCDBSwift.Database, server: CatalogServerKey) throws -> [CatalogCachedArtist] {
        guard !rows.isEmpty else {
            return []
        }
        var lists: [String: [CatalogArtistAlbumRow]] = [:]
        for chunk in QueryChunking.chunks(of: rows.map(\.artistID)) {
            let found: [CatalogArtistAlbumRow] = try db.getObjects(
                fromTable: CatalogArtistAlbumRow.tableName,
                where: CatalogArtistAlbumRow.Properties.serverKey == server.rawValue
                    && CatalogArtistAlbumRow.Properties.artistID.in(chunk),
            )
            for row in found {
                lists[row.artistID, default: []].append(row)
            }
        }
        let storedAlbumIDs = try existingIDs(
            db,
            ids: lists.values.flatMap { $0.map(\.albumID) },
            table: CatalogAlbumRow.tableName,
            column: CatalogAlbumRow.Properties.albumID.asProperty(),
            serverColumn: CatalogAlbumRow.Properties.serverKey.asProperty(),
            server: server,
        )
        return rows.map { row in
            let listed = (lists[row.artistID] ?? []).sorted { $0.position < $1.position }.map(\.albumID)
            let albumIDs = listed.filter { storedAlbumIDs.contains($0) }
            let completeness: CatalogCompleteness = if row.isComplete, albumIDs.count == listed.count {
                .complete
            } else if !albumIDs.isEmpty || row.fetchedAt != nil {
                .partial
            } else {
                .stub
            }
            return CatalogCachedArtist(
                record: row.record,
                artistKey: row.artistKey,
                albumIDs: albumIDs,
                completeness: completeness,
                state: CatalogEntityState(rawValue: row.state) ?? .present,
                fetchedAt: row.fetchedAt.catalogDate,
            )
        }
    }

    func existingIDs(
        _ db: WCDBSwift.Database,
        ids: [String],
        table: String,
        column: Property,
        serverColumn: Property,
        server: CatalogServerKey,
    ) throws -> Set<String> {
        var result = Set<String>()
        for chunk in QueryChunking.chunks(of: ids) {
            let values = try db.getColumn(
                on: column,
                fromTable: table,
                where: serverColumn == server.rawValue && column.in(chunk),
            )
            for value in values {
                result.insert(value.stringValue)
            }
        }
        return result
    }
}

enum CatalogCacheFileError: Error {
    case unsupportedVersion(Int)
}

/// Rows per table, all servers together; the caps apply to the file.
struct CatalogRowCounts: Equatable {
    var albums = 0
    var songs = 0
    var artists = 0
    var servers = 0

    static func read(from db: WCDBSwift.Database) throws -> CatalogRowCounts {
        func count(_ table: String, _ column: Column) throws -> Int {
            try Int(db.getValue(on: column.count(), fromTable: table).int64Value)
        }
        return try CatalogRowCounts(
            albums: count(CatalogAlbumRow.tableName, CatalogAlbumRow.Properties.any),
            songs: count(CatalogSongRow.tableName, CatalogSongRow.Properties.any),
            artists: count(CatalogArtistRow.tableName, CatalogArtistRow.Properties.any),
            servers: count(CatalogServerRow.tableName, CatalogServerRow.Properties.any),
        )
    }

    func exceeds(_ limits: CatalogCacheLimits) -> Bool {
        albums > limits.maximumAlbums
            || songs > limits.maximumSongs
            || artists > limits.maximumArtists
            || servers > limits.maximumServers
    }
}

/// What the generic read, touch and eviction helpers need from a row.
protocol CatalogServerScopedRow: TableDecodable {
    static var tableName: String { get }
    static var serverKeyProperty: Property { get }
    static var idProperty: Property { get }
    static var accessedAtProperty: Property { get }
    static var stateProperty: Property { get }
    static var fetchedAtProperty: Property { get }
    var idValue: String { get }
    var accessedAtValue: Double { get }
    var stateValue: Int { get }
    var fetchedAtValue: Double? { get }
}

extension CatalogAlbumRow: CatalogServerScopedRow {
    static var serverKeyProperty: Property {
        Properties.serverKey.asProperty()
    }

    static var stateProperty: Property {
        Properties.state.asProperty()
    }

    static var fetchedAtProperty: Property {
        Properties.fetchedAt.asProperty()
    }

    static var idProperty: Property {
        Properties.albumID.asProperty()
    }

    static var accessedAtProperty: Property {
        Properties.accessedAt.asProperty()
    }

    var idValue: String {
        albumID
    }

    var accessedAtValue: Double {
        accessedAt
    }

    var stateValue: Int {
        state
    }

    var fetchedAtValue: Double? {
        fetchedAt
    }
}

extension CatalogSongRow: CatalogServerScopedRow {
    static var serverKeyProperty: Property {
        Properties.serverKey.asProperty()
    }

    static var stateProperty: Property {
        Properties.state.asProperty()
    }

    static var fetchedAtProperty: Property {
        Properties.fetchedAt.asProperty()
    }

    static var idProperty: Property {
        Properties.songID.asProperty()
    }

    static var accessedAtProperty: Property {
        Properties.accessedAt.asProperty()
    }

    var idValue: String {
        songID
    }

    var accessedAtValue: Double {
        accessedAt
    }

    var stateValue: Int {
        state
    }

    var fetchedAtValue: Double? {
        fetchedAt
    }
}

extension CatalogArtistRow: CatalogServerScopedRow {
    static var serverKeyProperty: Property {
        Properties.serverKey.asProperty()
    }

    static var stateProperty: Property {
        Properties.state.asProperty()
    }

    static var fetchedAtProperty: Property {
        Properties.fetchedAt.asProperty()
    }

    static var idProperty: Property {
        Properties.artistID.asProperty()
    }

    static var accessedAtProperty: Property {
        Properties.accessedAt.asProperty()
    }

    var idValue: String {
        artistID
    }

    var accessedAtValue: Double {
        accessedAt
    }

    var stateValue: Int {
        state
    }

    var fetchedAtValue: Double? {
        fetchedAt
    }
}
