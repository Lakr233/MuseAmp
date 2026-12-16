import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit

/// An in-memory library for the search engine. Albums are derived from the
/// tracks unless set. Reads can be made to fail.
final nonisolated class FakeLibrarySearchSource: LibrarySearchSource, @unchecked Sendable {
    nonisolated struct ReadFailure: Error {}

    private let lock = NSLock()
    private var trackList: [AudioTrackRecord] = []
    private var albumOverride: [AlbumGroup]?
    private var playlistList: [Playlist] = []
    private var lyricsByTrackID: [String: String] = [:]
    private var failsReads = false
    private var fullReadCount = 0

    init(tracks: [AudioTrackRecord] = [], lyrics: [String: String] = [:], playlists: [Playlist] = []) {
        trackList = tracks
        lyricsByTrackID = lyrics
        playlistList = playlists
    }

    // MARK: Changing the library

    func setTracks(_ tracks: [AudioTrackRecord]) {
        lock.withLock { trackList = tracks }
    }

    func upsert(_ track: AudioTrackRecord) {
        lock.withLock {
            if let index = trackList.firstIndex(where: { $0.trackID == track.trackID }) {
                trackList[index] = track
            } else {
                trackList.append(track)
            }
        }
    }

    func remove(trackID: String) {
        lock.withLock { trackList.removeAll { $0.trackID == trackID } }
    }

    func setLyrics(_ lyrics: String?, for trackID: String) {
        lock.withLock { lyricsByTrackID[trackID] = lyrics }
    }

    func setPlaylists(_ playlists: [Playlist]) {
        lock.withLock { playlistList = playlists }
    }

    func setAlbums(_ albums: [AlbumGroup]?) {
        lock.withLock { albumOverride = albums }
    }

    func setFailsReads(_ fails: Bool) {
        lock.withLock { failsReads = fails }
    }

    var fullReads: Int {
        lock.withLock { fullReadCount }
    }

    // MARK: LibrarySearchSource

    func allTracks() throws -> [AudioTrackRecord] {
        try lock.withLock {
            guard !failsReads else {
                throw ReadFailure()
            }
            fullReadCount += 1
            return trackList
        }
    }

    func tracks(byIDs trackIDs: Set<String>) throws -> [String: AudioTrackRecord] {
        try lock.withLock {
            guard !failsReads else {
                throw ReadFailure()
            }
            var rows: [String: AudioTrackRecord] = [:]
            for track in trackList where trackIDs.contains(track.trackID) {
                rows[track.trackID] = track
            }
            return rows
        }
    }

    func albums() throws -> [AlbumGroup] {
        try lock.withLock {
            guard !failsReads else {
                throw ReadFailure()
            }
            return albumOverride ?? Self.albums(from: trackList)
        }
    }

    func albums(byIDs albumIDs: Set<String>) throws -> [String: AlbumGroup] {
        let all = try albums()
        var groups: [String: AlbumGroup] = [:]
        for album in all where albumIDs.contains(album.albumID) {
            groups[album.albumID] = album
        }
        return groups
    }

    func playlists() throws -> [Playlist] {
        try lock.withLock {
            guard !failsReads else {
                throw ReadFailure()
            }
            return playlistList
        }
    }

    func trackIDsWithLyrics(among trackIDs: [String]) -> Set<String> {
        lock.withLock { Set(trackIDs.filter { lyricsByTrackID[$0] != nil }) }
    }

    func lyrics(for trackID: String) -> String? {
        lock.withLock { lyricsByTrackID[trackID] }
    }

    static func albums(from tracks: [AudioTrackRecord]) -> [AlbumGroup] {
        var order: [String] = []
        var grouped: [String: [AudioTrackRecord]] = [:]
        for track in tracks {
            if grouped[track.albumID] == nil {
                order.append(track.albumID)
            }
            grouped[track.albumID, default: []].append(track)
        }
        return order.compactMap { albumID in
            guard let tracks = grouped[albumID], let first = tracks.first else {
                return nil
            }
            return AlbumGroup(
                albumID: albumID,
                albumTitle: first.albumTitle,
                artistName: first.artistName,
                albumArtistName: first.albumArtistName,
                trackCount: tracks.count,
                artworkTrackID: first.trackID,
                totalDurationSeconds: tracks.reduce(0) { $0 + $1.durationSeconds },
            )
        }
    }
}

nonisolated func searchTrack(
    _ trackID: String,
    title: String,
    artist: String = "Artist",
    album: String? = nil,
    albumID: String? = nil,
    albumArtist: String? = nil,
    duration: Double = 200,
    trackNumber: Int = 1,
) -> AudioTrackRecord {
    let albumTitle = album ?? "Album \(trackID)"
    return AudioTrackRecord(
        trackID: trackID,
        albumID: albumID ?? "album-\(albumTitle)",
        fileExtension: "m4a",
        relativePath: "\(trackID).m4a",
        fileSizeBytes: 1024,
        fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
        durationSeconds: duration,
        title: title,
        artistName: artist,
        albumTitle: albumTitle,
        albumArtistName: albumArtist ?? artist,
        trackNumber: trackNumber,
        discNumber: 1,
        hasEmbeddedLyrics: false,
        hasEmbeddedArtwork: false,
        sourceKind: .unknown,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
    )
}

nonisolated func searchQuery(_ text: String) -> SearchQuery {
    guard let query = SearchQuery(text) else {
        preconditionFailure("not a query: \(text)")
    }
    return query
}

/// An engine with its index built (titles and lyrics).
func makeReadyEngine(_ source: FakeLibrarySearchSource, includesArtists: Bool = false) async -> LibrarySearchEngine {
    let engine = LibrarySearchEngine(source: source, includesArtists: includesArtists)
    await engine.prepare()
    await waitUntil(engine, is: .ready)
    return engine
}

/// Polls until the engine's index reaches `state`, at most 10 seconds.
func waitUntil(_ engine: LibrarySearchEngine, is state: SearchIndexState) async {
    let deadline = Date().addingTimeInterval(10)
    while await engine.indexState != state, Date() < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// Polls `condition` every 5 ms for at most 10 seconds.
@discardableResult
func eventually(_ condition: () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
        if await condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

extension LocalSearchResults {
    var kinds: [SearchSectionKind] {
        sections.map(\.kind)
    }

    func section(_ kind: SearchSectionKind) -> SearchResultSection? {
        sections.first { $0.kind == kind }
    }

    func rowIDs(_ kind: SearchSectionKind) -> [SearchRowID] {
        section(kind)?.rows.map(\.id) ?? []
    }
}

nonisolated func catalogSong(
    _ id: String,
    title: String,
    artist: String = "Artist",
    album: String = "Album",
    durationMillis: Int? = 200_000,
) -> CatalogSong {
    CatalogSong(
        id: id,
        type: "songs",
        href: nil,
        attributes: CatalogSongAttributes(name: title, artistName: artist, albumName: album, durationInMillis: durationMillis),
        relationships: nil,
    )
}

nonisolated func catalogAlbum(_ id: String, title: String, artist: String = "Artist", trackCount: Int? = 10) -> CatalogAlbum {
    CatalogAlbum(
        id: id,
        type: "albums",
        href: nil,
        attributes: CatalogAlbumAttributes(artistName: artist, name: title, trackCount: trackCount),
        relationships: nil,
    )
}

nonisolated func catalogArtist(_ id: String, name: String) -> CatalogArtist {
    CatalogArtist(id: id, attributes: CatalogArtistAttributes(name: name))
}

/// A server that answers each `search3` call through `respond`, recording
/// the calls. `respond` may sleep to simulate a slow answer.
final nonisolated class FakeSearchCatalogClient: SearchCatalogClient, @unchecked Sendable {
    nonisolated struct Call: Hashable, Sendable {
        let query: String
        let songs: SearchPageRequest
        let albums: SearchPageRequest
        let artists: SearchPageRequest
    }

    nonisolated struct Failure: Error {}

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var responder: @Sendable (Call) async throws -> ServerSearchResults

    init(_ respond: @escaping @Sendable (Call) async throws -> ServerSearchResults = { _ in ServerSearchResults() }) {
        responder = respond
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    func setResponder(_ respond: @escaping @Sendable (Call) async throws -> ServerSearchResults) {
        lock.withLock { responder = respond }
    }

    func searchCatalog(
        query: String,
        songs: SearchPageRequest,
        albums: SearchPageRequest,
        artists: SearchPageRequest,
    ) async throws -> ServerSearchResults {
        let call = Call(query: query, songs: songs, albums: albums, artists: artists)
        let respond = lock.withLock {
            recorded.append(call)
            return responder
        }
        return try await respond(call)
    }
}
