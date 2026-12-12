//
//  CarPlayContentBuilder.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

import Foundation
import MuseAmpDatabaseKit

/// Turns library models into CarPlay list content. Pure and free of the
/// CarPlay framework, so it is shared by every platform and unit tested.
/// Callers pass models already in the order the iPhone shows them.
nonisolated enum CarPlayContentBuilder {
    /// Albums shown in the Recently Played section at most.
    static let recentlyPlayedAlbumLimit = 5

    // MARK: - Albums

    static func albums(
        _ albums: [AlbumGroup],
        recentlyPlayed: [AlbumGroup],
        limits: CarPlayListLimits,
    ) -> CarPlayListContent {
        let title = String(localized: "Albums")
        guard !albums.isEmpty else {
            return CarPlayListContent(
                title: title,
                sections: [],
                emptyTitle: String(localized: "No Albums Yet"),
                emptySubtitle: String(localized: "Albums you save will appear here"),
            )
        }

        let recentRows = recentlyPlayed
            .prefix(recentlyPlayedAlbumLimit)
            .map { albumRow($0, idPrefix: "recent") }
        let albumRows = albums.map { albumRow($0, idPrefix: "album") }

        let sections: [CarPlaySection] = if recentRows.isEmpty {
            [CarPlaySection(rows: albumRows, style: .tiles)]
        } else {
            [
                CarPlaySection(header: String(localized: "Recently Played"), rows: recentRows, style: .shelf),
                CarPlaySection(header: title, rows: albumRows, style: .tiles),
            ]
        }
        return CarPlayListContent(title: title, sections: fitted(sections, to: limits))
    }

    static func albumDetail(
        album: AlbumGroup?,
        albumID: String,
        tracks: [AudioTrackRecord],
        limits: CarPlayListLimits,
    ) -> CarPlayListContent {
        let title = album?.albumTitle.nilIfEmpty
            ?? tracks.first?.albumTitle.nilIfEmpty
            ?? String(localized: "Unknown Album")
        guard !tracks.isEmpty else {
            return CarPlayListContent(
                title: title,
                sections: [],
                emptyTitle: String(localized: "No Songs Yet"),
            )
        }

        let albumArtist = album?.artistName ?? ""
        let trackRows = tracks.map { track in
            CarPlayRow(
                id: "track-\(track.trackID)",
                title: track.title.sanitizedTrackTitle,
                detail: track.artistName == albumArtist ? nil : track.artistName,
                action: .playAlbum(albumID: albumID, startTrackID: track.trackID, shuffle: false),
                trackID: track.trackID,
            )
        }
        let play = CarPlayRowAction.playAlbum(albumID: albumID, startTrackID: nil, shuffle: false)
        let shuffle = CarPlayRowAction.playAlbum(albumID: albumID, startTrackID: nil, shuffle: true)
        let sections = [
            playbackSection(play: play, shuffle: shuffle),
            CarPlaySection(rows: trackRows),
        ]
        let header = CarPlayListHeader(
            title: title,
            subtitle: album?.artistName.nilIfEmpty ?? tracks.first?.artistName.nilIfEmpty,
            detail: songCountText(tracks.count),
            artwork: .track(id: album?.artworkTrackID ?? tracks[0].trackID),
            buttons: playbackButtons(play: play, shuffle: shuffle),
        )
        return CarPlayListContent(title: title, sections: fitted(sections, to: limits), header: header)
    }

    static func albumRow(_ album: AlbumGroup, idPrefix: String) -> CarPlayRow {
        CarPlayRow(
            id: "\(idPrefix)-\(album.albumID)",
            title: album.albumTitle.nilIfEmpty ?? String(localized: "Unknown Album"),
            detail: album.artistName.nilIfEmpty ?? String(localized: "Unknown Artist"),
            artwork: .track(id: album.artworkTrackID ?? album.albumID),
            action: .openAlbum(albumID: album.albumID),
        )
    }

    // MARK: - Songs

    static func songs(
        _ tracks: [AudioTrackRecord],
        limits: CarPlayListLimits,
    ) -> CarPlayListContent {
        let title = String(localized: "Songs")
        guard !tracks.isEmpty else {
            return CarPlayListContent(
                title: title,
                sections: [],
                emptyTitle: String(localized: "No Songs Yet"),
                emptySubtitle: String(localized: "Songs you save will appear here"),
            )
        }

        let shuffleRow = CarPlayRow(
            id: "shuffle-library",
            title: String(localized: "Shuffle"),
            artwork: .symbol("shuffle"),
            action: .playLibrary(startTrackID: nil, shuffle: true),
        )
        let songRows = tracks.map { track in
            CarPlayRow(
                id: "song-\(track.trackID)",
                title: track.title.sanitizedTrackTitle,
                detail: [track.artistName, track.albumTitle].joinedForDisplay,
                artwork: .track(id: track.trackID),
                action: .playLibrary(startTrackID: track.trackID, shuffle: false),
                trackID: track.trackID,
            )
        }
        let sections = [
            CarPlaySection(rows: [shuffleRow]),
            CarPlaySection(rows: songRows),
        ]
        return CarPlayListContent(title: title, sections: fitted(sections, to: limits))
    }

    // MARK: - Playlists

    static func playlists(
        _ playlists: [Playlist],
        limits: CarPlayListLimits,
    ) -> CarPlayListContent {
        let title = String(localized: "Playlists")
        let ordered = likedSongsFirst(playlists)
        guard !ordered.isEmpty else {
            return CarPlayListContent(
                title: title,
                sections: [],
                emptyTitle: String(localized: "No Playlists Yet"),
            )
        }

        let rows = ordered.map { playlist in
            CarPlayRow(
                id: "playlist-\(playlist.id.uuidString)",
                title: playlist.name,
                detail: songCountText(playlist.songs.count),
                artwork: .playlist(id: playlist.id),
                action: .openPlaylist(id: playlist.id),
            )
        }
        return CarPlayListContent(title: title, sections: fitted([CarPlaySection(rows: rows, style: .tiles)], to: limits))
    }

    static func playlistDetail(
        _ playlist: Playlist,
        limits: CarPlayListLimits,
    ) -> CarPlayListContent {
        guard !playlist.songs.isEmpty else {
            return CarPlayListContent(
                title: playlist.name,
                sections: [],
                emptyTitle: String(localized: "No Songs Yet"),
            )
        }

        let songRows = playlist.songs.enumerated().map { index, entry in
            CarPlayRow(
                id: "entry-\(index)-\(entry.trackID)",
                title: entry.title.sanitizedTrackTitle,
                detail: [entry.artistName, entry.albumTitle ?? ""].joinedForDisplay,
                artwork: .track(id: entry.trackID),
                action: .playPlaylist(id: playlist.id, startEntryID: entry.entryID, shuffle: false),
                trackID: entry.trackID,
            )
        }
        let play = CarPlayRowAction.playPlaylist(id: playlist.id, startEntryID: nil, shuffle: false)
        let shuffle = CarPlayRowAction.playPlaylist(id: playlist.id, startEntryID: nil, shuffle: true)
        let sections = [
            playbackSection(play: play, shuffle: shuffle),
            CarPlaySection(rows: songRows),
        ]
        let header = CarPlayListHeader(
            title: playlist.name,
            subtitle: songCountText(playlist.songs.count),
            detail: nil,
            artwork: .playlist(id: playlist.id),
            buttons: playbackButtons(play: play, shuffle: shuffle),
        )
        return CarPlayListContent(title: playlist.name, sections: fitted(sections, to: limits), header: header)
    }

    /// Liked Songs leads, the rest keep the order they arrive in.
    static func likedSongsFirst(_ playlists: [Playlist]) -> [Playlist] {
        let liked = playlists.filter(\.isLikedSongsPlaylist)
        let others = playlists.filter { !$0.isLikedSongsPlaylist }
        return liked + others
    }

    // MARK: - Queue

    /// The playing song and what follows it. Earlier songs are left out, and
    /// a long queue is cut after the songs the list can hold.
    static func upNext(
        queue: [PlaybackTrack],
        playerIndex: Int?,
        limits: CarPlayListLimits,
    ) -> CarPlayListContent {
        let title = String(localized: "Queue")
        guard let playerIndex, queue.indices.contains(playerIndex) else {
            return CarPlayListContent(
                title: title,
                sections: [],
                emptyTitle: String(localized: "Queue is Empty"),
            )
        }

        let rows = (playerIndex ..< queue.count).map { queueRow(queue[$0], queueIndex: $0) }
        return CarPlayListContent(title: title, sections: fitted([CarPlaySection(rows: rows)], to: limits))
    }

    /// A queued song. Selecting it jumps there.
    static func queueRow(_ track: PlaybackTrack, queueIndex: Int) -> CarPlayRow {
        CarPlayRow(
            id: "queue-\(queueIndex)-\(track.id)",
            title: track.title.sanitizedTrackTitle,
            detail: [track.artistName, track.albumName ?? ""].joinedForDisplay,
            artwork: queueArtwork(for: track),
            action: .skipToQueueTrack(trackID: track.id, queueIndex: queueIndex),
            trackID: track.id,
        )
    }

    static func queueArtwork(for track: PlaybackTrack) -> CarPlayArtwork {
        track.artworkURL.map(CarPlayArtwork.url) ?? .track(id: track.id)
    }

    // MARK: - Now Playing

    /// The playing song, then the songs after it, which jump there when
    /// selected. A car that shows the header shows the song there with
    /// its artwork, and the list holds only what comes next.
    /// `libraryAlbumID` is the playing song's album when the library has
    /// it, which the header offers to open.
    static func nowPlaying(
        queue: [PlaybackTrack],
        playerIndex: Int?,
        libraryAlbumID: String?,
        limits: CarPlayListLimits,
    ) -> CarPlayListContent {
        let title = String(localized: "Now Playing")
        guard let playerIndex, queue.indices.contains(playerIndex) else {
            return CarPlayListContent(
                title: title,
                sections: [],
                emptyTitle: String(localized: "Nothing Playing"),
            )
        }

        let current = queue[playerIndex]
        let currentRow = CarPlayRow(
            id: "current-\(playerIndex)-\(current.id)",
            title: current.title.sanitizedTrackTitle,
            detail: [current.artistName, current.albumName ?? ""].joinedForDisplay,
            artwork: queueArtwork(for: current),
            action: .showNowPlaying,
            trackID: current.id,
        )
        let upcomingRows = (playerIndex + 1 ..< queue.count).map { queueRow(queue[$0], queueIndex: $0) }
        let sections = [
            CarPlaySection(rows: [currentRow], style: .currentSong),
            CarPlaySection(rows: upcomingRows),
        ]

        var buttons = [
            CarPlayListHeader.Button(title: title, symbolName: "waveform", action: .showNowPlaying),
        ]
        if let libraryAlbumID {
            buttons.append(CarPlayListHeader.Button(
                title: String(localized: "Open Album"),
                symbolName: "square.stack",
                action: .openAlbum(albumID: libraryAlbumID),
            ))
        }
        let header = CarPlayListHeader(
            title: currentRow.title,
            subtitle: current.artistName.nilIfEmpty,
            detail: current.albumName?.nilIfEmpty,
            artwork: currentRow.artwork,
            buttons: buttons,
        )
        return CarPlayListContent(title: title, sections: fitted(sections, to: limits), header: header)
    }

    // MARK: - Selection

    /// Where a playlist starts for a row, looked up by entry so that a
    /// playlist edited since the list was built still plays the right song.
    static func playlistStart(
        entryID: String?,
        in entries: [PlaylistEntry],
    ) -> CarPlayPlaylistStart {
        guard let entryID else {
            return .beginning
        }
        guard let index = entries.firstIndex(where: { $0.entryID == entryID }) else {
            return .removed
        }
        return .entry(index: index)
    }

    /// Where a queue row's song is now. The song stays at its old position
    /// unless the queue changed. Otherwise the copy of the song nearest
    /// its old position, from the playing song on, is used, since earlier
    /// songs are not in the list. Returns nil when the song is no longer
    /// queued there.
    static func queueIndex(
        of trackID: String,
        near previousIndex: Int,
        in queue: [PlaybackTrack],
        playerIndex: Int?,
    ) -> Int? {
        if queue.indices.contains(previousIndex), queue[previousIndex].id == trackID {
            return previousIndex
        }
        let firstListed = playerIndex ?? 0
        return queue.indices
            .filter { $0 >= firstListed && queue[$0].id == trackID }
            .min { abs($0 - previousIndex) < abs($1 - previousIndex) }
    }

    // MARK: - Search

    /// Albums, then playlists, then songs matching the query. Songs play
    /// in the order of the results.
    static func searchResults(
        query: String,
        albums: [AlbumGroup],
        playlists: [Playlist],
        matchingTracks: [AudioTrackRecord],
        maximumCount: Int,
    ) -> [CarPlayRow] {
        let queryForms = SearchTextMatcher.normalizedQueryForms(
            for: query.trimmingCharacters(in: .whitespacesAndNewlines),
        )
        guard !queryForms.isEmpty, maximumCount > 0 else {
            return []
        }

        let albumRows = albums
            .filter {
                SearchTextMatcher.matches($0.albumTitle, queryForms: queryForms)
                    || SearchTextMatcher.matches($0.artistName, queryForms: queryForms)
            }
            .prefix(searchGroupLimit)
            .map { albumRow($0, idPrefix: "search-album") }
        let playlistRows = likedSongsFirst(playlists)
            .filter { SearchTextMatcher.matches($0.name, queryForms: queryForms) }
            .prefix(searchGroupLimit)
            .map { playlist in
                CarPlayRow(
                    id: "search-playlist-\(playlist.id.uuidString)",
                    title: playlist.name,
                    detail: songCountText(playlist.songs.count),
                    artwork: .playlist(id: playlist.id),
                    action: .openPlaylist(id: playlist.id),
                )
            }
        let trackIDs = matchingTracks.map(\.trackID)
        let songRows = matchingTracks.map { track in
            CarPlayRow(
                id: "search-song-\(track.trackID)",
                title: track.title.sanitizedTrackTitle,
                detail: [track.artistName, track.albumTitle].joinedForDisplay,
                artwork: .track(id: track.trackID),
                action: .playTracks(trackIDs: trackIDs, startTrackID: track.trackID),
                trackID: track.trackID,
            )
        }
        return Array((albumRows + playlistRows + songRows).prefix(maximumCount))
    }

    static let searchGroupLimit = 5

    // MARK: - Shared

    static func playbackSection(play: CarPlayRowAction, shuffle: CarPlayRowAction) -> CarPlaySection {
        CarPlaySection(rows: [
            CarPlayRow(id: "play", title: String(localized: "Play"), artwork: .symbol("play.fill"), action: play),
            CarPlayRow(id: "shuffle", title: String(localized: "Shuffle"), artwork: .symbol("shuffle"), action: shuffle),
        ], style: .playbackActions)
    }

    static func playbackButtons(play: CarPlayRowAction, shuffle: CarPlayRowAction) -> [CarPlayListHeader.Button] {
        [
            CarPlayListHeader.Button(title: String(localized: "Play"), symbolName: "play.fill", action: play),
            CarPlayListHeader.Button(title: String(localized: "Shuffle"), symbolName: "shuffle", action: shuffle),
        ]
    }

    static func songCountText(_ count: Int) -> String {
        count == 1 ? String(localized: "1 song") : String(localized: "\(count) songs")
    }

    /// Keeps at most `maximumSectionCount` sections and `maximumItemCount`
    /// rows across them, in order. Rows past the limit are dropped, and so
    /// is a section left without rows.
    static func fitted(_ sections: [CarPlaySection], to limits: CarPlayListLimits) -> [CarPlaySection] {
        var remaining = max(limits.maximumItemCount, 0)
        var result: [CarPlaySection] = []
        for section in sections where !section.rows.isEmpty {
            guard result.count < limits.maximumSectionCount, remaining > 0 else {
                break
            }
            var fittedSection = section
            fittedSection.rows = Array(section.rows.prefix(remaining))
            remaining -= fittedSection.rows.count
            result.append(fittedSection)
        }
        return result
    }
}
