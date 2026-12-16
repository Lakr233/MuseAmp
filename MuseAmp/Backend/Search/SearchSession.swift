//
//  SearchSession.swift
//  MuseAmp
//
//  Stand-in for the engine branch, which owns this folder: its version of
//  this file replaces this one when the two branches are merged. It answers
//  from the library with a plain substring search, and can be held in one
//  state with the launch environment variable `MUSEAMP_SEARCH_STATE`
//  (pending, failed, offline, preparing, loading).
//

import Combine
import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

@MainActor
final class SearchSession {
    private let libraryDatabase: MusicLibraryDatabase
    private let lyricsCacheStore: LyricsCacheStore
    private let playlistStore: PlaylistStore
    private let apiClient: APIClient
    private let historyStore: SearchHistoryStore
    private let library = StandInLibrary()
    private let forcedState = ProcessInfo.processInfo.environment["MUSEAMP_SEARCH_STATE"]

    private let subject: CurrentValueSubject<SearchViewState, Never>
    private var task: Task<Void, Never>?
    private var expandedTrackIDs: Set<String> = []
    private var serverSongs: [CatalogSong] = []
    private var serverAlbums: [CatalogAlbum] = []
    private var canLoadMore = false
    private nonisolated(unsafe) var observers: [any NSObjectProtocol] = []

    /// Scroll position to carry over when the layout changes.
    var scrollAnchor: SearchRowID?

    init(
        libraryDatabase: MusicLibraryDatabase,
        lyricsCacheStore: LyricsCacheStore,
        playlistStore: PlaylistStore,
        apiClient: APIClient,
        history: SearchHistoryStore = SearchHistoryStore(),
    ) {
        self.libraryDatabase = libraryDatabase
        self.lyricsCacheStore = lyricsCacheStore
        self.playlistStore = playlistStore
        self.apiClient = apiClient
        historyStore = history
        subject = CurrentValueSubject(SearchViewState(history: history.load()))
        for name in [Notification.Name.libraryDidSync, .playlistsDidChange, .serverConfigurationDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.run(keepingServerRows: name != .serverConfigurationDidChange) }
            })
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    var state: SearchViewState {
        subject.value
    }

    var statePublisher: AnyPublisher<SearchViewState, Never> {
        subject.eraseToAnyPublisher()
    }

    func activate() {}

    func updateText(_ text: String, isComposing: Bool) {
        guard !isComposing, text != state.text else { return }
        guard let query = SearchQuery(text) else {
            clear(text: text)
            return
        }
        let isSameQuery = query == state.query
        update {
            $0.text = text
            $0.query = query
        }
        guard !isSameQuery else { return }
        expandedTrackIDs = []
        run(keepingServerRows: false)
    }

    func selectScope(_ scope: SearchScope) {
        guard scope != state.scope else { return }
        expandedTrackIDs = []
        update { $0.scope = scope }
        run(keepingServerRows: true)
    }

    func commit() {
        guard let query = state.query else { return }
        update { $0.history = historyStore.record(query.text, in: $0.history) }
    }

    func clear() {
        clear(text: "")
    }

    func loadMoreIfNeeded(after row: SearchRowID) {
        guard canLoadMore, let query = state.query,
              let section = state.sections.first(where: { $0.rows.suffix(5).contains { $0.id == row } }),
              section.kind == .serverSongs || section.kind == .serverAlbums
        else { return }
        canLoadMore = false
        let songCount = serverSongs.count
        Task { [weak self, apiClient] in
            let more = await (try? apiClient.searchSongs(query: query.text, limit: 25, offset: songCount)) ?? []
            guard let self, state.query == query, !more.isEmpty else { return }
            serverSongs += more.filter { song in !self.serverSongs.contains { $0.id == song.id } }
            canLoadMore = more.count == 25
            run(keepingServerRows: true)
        }
    }

    func expandLyrics(trackID: String) {
        expandedTrackIDs.insert(trackID)
        run(keepingServerRows: true)
    }

    func retryServer() {
        run(keepingServerRows: false)
    }

    func removeHistory(_ entry: String) {
        update { $0.history.removeAll { $0 == entry } }
        historyStore.save(state.history)
    }

    func clearHistory() {
        historyStore.clear()
        update { $0.history = [] }
    }

    // MARK: - Running

    private func update(_ change: (inout SearchViewState) -> Void) {
        var next = state
        change(&next)
        guard next != state else { return }
        subject.send(next)
    }

    private func clear(text: String) {
        task?.cancel()
        serverSongs = []
        serverAlbums = []
        subject.send(SearchViewState(text: text, history: state.history))
    }

    private func run(keepingServerRows: Bool) {
        guard let query = state.query else { return }
        task?.cancel()
        if !keepingServerRows {
            serverSongs = []
            serverAlbums = []
            update { $0.hasAnswer = false }
        }
        let asksServer = !keepingServerRows && AppPreferences.currentSubsonicConfiguration != nil && forcedState == nil
        task = Task { [weak self] in
            guard let self, forcedState != "loading" else { return }
            let scope = state.scope
            await library.load(
                tracks: (try? libraryDatabase.allTracks()) ?? [],
                albums: (try? libraryDatabase.allAlbums()) ?? [],
                playlists: playlistStore.playlists,
                lyrics: lyricsCacheStore,
            )
            let local = await library.search(query, scope: scope, expanded: expandedTrackIDs)
            guard !Task.isCancelled else { return }
            let activity: SearchActivity = switch forcedState {
            case "pending": .searchingServer
            case "failed": .serverFailed
            case "offline": .offline
            case "preparing": .preparingLyrics
            default: asksServer ? .searchingServer : state.activity
            }
            let shownActivity = keepingServerRows ? state.activity : activity
            let sections = await local + library.serverSections(query, scope: scope, songs: serverSongs, albums: serverAlbums)
            guard !Task.isCancelled else { return }
            update {
                $0.sections = sections
                $0.activity = shownActivity == .searchingServer && !asksServer && forcedState == nil ? .none : shownActivity
                $0.hasAnswer = true
            }
            guard asksServer else { return }
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
                async let songs = apiClient.searchSongs(query: query.text, limit: 25, offset: 0)
                async let albums = apiClient.searchAlbums(query: query.text, limit: 25, offset: 0)
                (serverSongs, serverAlbums) = try await (songs, albums)
                canLoadMore = serverSongs.count == 25
                let remote = await library.serverSections(query, scope: state.scope, songs: serverSongs, albums: serverAlbums)
                guard !Task.isCancelled else { return }
                update {
                    $0.sections = local + remote
                    $0.activity = .none
                }
            } catch {
                guard !Task.isCancelled else { return }
                update { $0.activity = .serverFailed }
            }
        }
    }
}

// MARK: - Library

private actor StandInLibrary {
    private struct Entry {
        let track: AudioTrackRecord
        let title: String
        let lines: [LyricLine]
        let isSynced: Bool
    }

    private var entries: [Entry] = []
    private var albums: [AlbumGroup] = []
    private var playlists: [Playlist] = []
    private var folds: [String: StandInFolding.Folded] = [:]

    func load(tracks: [AudioTrackRecord], albums: [AlbumGroup], playlists: [Playlist], lyrics: LyricsCacheStore) {
        self.albums = albums
        self.playlists = playlists
        guard entries.map(\.track) != tracks else { return }
        entries = tracks.map { track in
            let timeline = LyricTimeline(lrc: lyrics.lyrics(for: track.trackID) ?? "")
            return Entry(
                track: track,
                title: track.title.sanitizedTrackTitle,
                lines: timeline.lines.filter { !$0.text.isEmpty },
                isSynced: timeline.isSynced,
            )
        }
    }

    private func highlight(_ text: String, _ query: SearchQuery) -> HighlightedText {
        let folded = folds[text] ?? StandInFolding.fold(text)
        folds[text] = folded
        return HighlightedText(text: text, ranges: StandInFolding.ranges(of: Array(query.foldedKey), in: folded))
    }

    func search(_ query: SearchQuery, scope: SearchScope, expanded: Set<String>) -> [SearchResultSection] {
        var sections: [SearchResultSection] = []
        func append(_ kind: SearchSectionKind, _ rows: [SearchRow], limit: Int) {
            guard !rows.isEmpty, scope == .all || scope == kind.scope else { return }
            let shown = scope == .all ? Array(rows.prefix(limit)) : rows
            sections.append(SearchResultSection(kind: kind, rows: shown, canShowAll: shown.count < rows.count))
        }

        let songs = entries.compactMap { entry -> SongSearchHit? in
            let hit = SongSearchHit(
                track: entry.track,
                title: highlight(entry.title, query),
                artist: highlight(entry.track.artistName, query),
                album: highlight(entry.track.albumTitle, query),
            )
            return [hit.title, hit.artist, hit.album].allSatisfy(\.ranges.isEmpty) ? nil : hit
        }.sorted { !$0.title.ranges.isEmpty && $1.title.ranges.isEmpty }
        append(.songs, songs.map(SearchRow.song), limit: 5)

        let albumHits = albums.compactMap { album -> AlbumSearchHit? in
            let hit = AlbumSearchHit(
                album: album,
                title: highlight(album.albumTitle, query),
                artist: highlight(album.artistName, query),
            )
            return hit.title.ranges.isEmpty && hit.artist.ranges.isEmpty ? nil : hit
        }.sorted { !$0.title.ranges.isEmpty && $1.title.ranges.isEmpty }
        append(.albums, albumHits.map(SearchRow.album), limit: 3)

        let playlistHits = playlists.compactMap { playlist -> PlaylistSearchHit? in
            let name = highlight(playlist.name, query)
            let song = playlist.songs.lazy
                .map { self.highlight($0.title.sanitizedTrackTitle, query) }
                .first { !$0.ranges.isEmpty }
            guard !name.ranges.isEmpty || song != nil else { return nil }
            return PlaylistSearchHit(
                playlistID: playlist.id,
                name: name,
                trackCount: playlist.songs.count,
                matchedSong: name.ranges.isEmpty ? song : nil,
            )
        }
        append(.playlists, playlistHits.map(SearchRow.playlist), limit: 3)

        var lyricRows: [SearchRow] = []
        var lyricSongCount = 0
        for entry in entries where query.foldedKey.count >= 2 {
            let passages = passages(in: entry, query: query)
            guard let best = passages.first else { continue }
            lyricSongCount += 1
            guard scope == .lyrics || lyricSongCount <= 3 else { continue }
            let others = scope == .lyrics ? Array(passages.dropFirst()) : []
            lyricRows.append(.lyrics(LyricsSearchHit(
                track: entry.track,
                title: highlight(entry.title, query),
                artist: highlight(entry.track.artistName, query),
                best: best,
                others: others,
            )))
            let shown = expanded.contains(entry.track.trackID) ? others : Array(others.prefix(2))
            lyricRows += shown.map { .lyricsPassage(track: entry.track, passage: $0) }
            if shown.count < others.count {
                lyricRows.append(.moreLyrics(trackID: entry.track.trackID, count: others.count - shown.count))
            }
        }
        if !lyricRows.isEmpty, scope == .all || scope == .lyrics {
            sections.append(SearchResultSection(
                kind: .lyrics, rows: lyricRows, canShowAll: scope == .all && lyricSongCount > 3,
            ))
        }
        return sections
    }

    func serverSections(
        _ query: SearchQuery,
        scope: SearchScope,
        songs: [CatalogSong],
        albums catalogAlbums: [CatalogAlbum],
    ) -> [SearchResultSection] {
        var sections: [SearchResultSection] = []
        let localTrackIDs = Set(entries.map(\.track.trackID))
        let localAlbumIDs = Set(albums.map(\.albumID))
        let songRows = songs.filter { !localTrackIDs.contains($0.id) }.map { song in
            SearchRow.serverSong(ServerSongHit(
                song: song,
                title: highlight(song.attributes.name.sanitizedTrackTitle, query),
                artist: highlight(song.attributes.artistName, query),
                album: highlight(song.attributes.albumName ?? "", query),
            ))
        }
        let albumRows = catalogAlbums.filter { !localAlbumIDs.contains($0.id) }.map { album in
            SearchRow.serverAlbum(ServerAlbumHit(
                album: album,
                title: highlight(album.attributes.name, query),
                artist: highlight(album.attributes.artistName, query),
            ))
        }
        for (kind, rows, limit) in [(SearchSectionKind.serverSongs, songRows, 5), (.serverAlbums, albumRows, 3)]
            where !rows.isEmpty && (scope == .all || scope == kind.scope)
        {
            let shown = scope == .all ? Array(rows.prefix(limit)) : rows
            sections.append(SearchResultSection(kind: kind, rows: shown, canShowAll: shown.count < rows.count))
        }
        return sections
    }

    private func passages(in entry: Entry, query: SearchQuery) -> [LyricsPassage] {
        var seen: Set<String> = []
        var passages: [LyricsPassage] = []
        func line(_ index: Int, ranges: [NSRange], isMatch: Bool) -> LyricsSnippetLine {
            LyricsSnippetLine(
                text: HighlightedText(text: entry.lines[index].text, ranges: ranges),
                time: entry.isSynced ? entry.lines[index].time : nil,
                isMatch: isMatch,
            )
        }
        for index in entry.lines.indices {
            let text = entry.lines[index].text
            let ranges = highlight(text, query).ranges
            if !ranges.isEmpty {
                guard seen.insert(text).inserted else { continue }
                var lines = [line(index, ranges: ranges, isMatch: true)]
                if index + 1 < entry.lines.count {
                    lines.append(line(index + 1, ranges: [], isMatch: false))
                } else if index > 0 {
                    lines.insert(line(index - 1, ranges: [], isMatch: false), at: 0)
                }
                passages.append(LyricsPassage(index: index, lines: lines))
            } else if index + 1 < entry.lines.count {
                let next = entry.lines[index + 1].text
                let length = (text as NSString).length
                guard highlight(next, query).ranges.isEmpty,
                      let range = highlight(text + "\n" + next, query).ranges.first,
                      seen.insert(text + "\n" + next).inserted
                else { continue }
                passages.append(LyricsPassage(index: index, lines: [
                    line(index, ranges: [NSRange(location: range.location, length: length - range.location)], isMatch: true),
                    line(index + 1, ranges: [NSRange(location: 0, length: NSMaxRange(range) - length - 1)], isMatch: true),
                ]))
            }
        }
        return passages
    }
}

// MARK: - Playback

extension PlaybackController {
    /// Stand-in: plays a moment of the opening before it seeks. The engine
    /// branch starts at the time itself.
    @discardableResult
    func play(
        _ track: PlaybackTrack,
        at startTime: TimeInterval,
        queueIfIdle: [PlaybackTrack],
        source: PlaybackSource,
    ) async -> Bool {
        if latestSnapshot.currentTrack?.id != track.id {
            if latestSnapshot.currentTrack == nil {
                guard await play(track: track, in: queueIfIdle, source: source) else { return false }
            } else {
                switch await playNext([track]) {
                case .queued, .alreadyQueued: next()
                case .failed: return false
                case .played, .resumed, .alreadyPlaying: break
                }
            }
        }
        seek(to: startTime)
        play()
        return true
    }
}
