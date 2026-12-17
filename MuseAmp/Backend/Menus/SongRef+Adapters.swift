//
//  SongRef+Adapters.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

// Every song type becomes a `SongRef` here, and a `SongRef` becomes the
// entry a playlist or Liked Songs stores. Each adapter keeps the album, so
// a song liked or added from any menu can still open its album.

nonisolated extension SongRef {
    init(_ record: AudioTrackRecord) {
        self.init(
            trackID: record.trackID,
            title: record.title,
            artistName: record.artistName,
            albumID: record.albumID,
            albumTitle: record.albumTitle,
            durationMillis: record.durationSeconds > 0 ? Int((record.durationSeconds * 1000).rounded()) : nil,
            trackNumber: record.trackNumber,
            relativePath: record.relativePath,
        )
    }

    init(_ row: LibrarySongRow) {
        self.init(
            trackID: row.trackID,
            title: row.title,
            artistName: row.artistName,
            albumID: row.albumID,
            albumTitle: row.albumTitle,
            durationMillis: row.durationSeconds > 0 ? Int((row.durationSeconds * 1000).rounded()) : nil,
            relativePath: row.relativePath,
        )
    }

    /// A playlist row keeps everything it stores, its row ID included.
    init(_ entry: PlaylistEntry) {
        self.init(
            trackID: entry.trackID,
            entryID: entry.entryID,
            title: entry.title,
            artistName: entry.artistName,
            albumID: entry.albumID,
            albumTitle: entry.albumTitle,
            artworkURL: entry.artworkURL,
            durationMillis: entry.durationMillis,
            trackNumber: entry.trackNumber,
            lyrics: entry.lyrics,
        )
    }

    /// A server song. Its cover is kept only when it is a plain URL: a
    /// cover built from a cover art ID is signed for this session, so only
    /// the ID comes along, for a download to sign again.
    init(_ song: CatalogSong, albumID: String? = nil, albumName: String? = nil) {
        self.init(
            trackID: song.id,
            title: song.attributes.name,
            artistName: song.attributes.artistName,
            albumID: albumID ?? song.relationships?.albums?.data.first?.id,
            albumTitle: albumName ?? song.attributes.albumName,
            artworkURL: Self.storableArtworkURL(song.attributes.artwork),
            durationMillis: song.attributes.durationInMillis,
            trackNumber: song.attributes.trackNumber,
            coverArtID: song.attributes.artwork?.coverArtID,
        )
    }

    /// A playing or queued song. Its artwork URL is a file on this device
    /// or a signed server URL, so it is left out; the library shows the
    /// cover by track ID.
    init(_ track: PlaybackTrack) {
        self.init(
            trackID: track.id,
            title: track.title,
            artistName: track.artistName,
            albumID: track.albumID,
            albumTitle: track.albumName,
            durationMillis: track.durationInSeconds.map { Int(($0 * 1000).rounded()) },
        )
    }

    /// A download task. Its artwork URL is resolved, so it is left out.
    init(_ task: ActiveDownloadTask) {
        self.init(
            trackID: task.trackID,
            title: task.title,
            artistName: task.artistName,
            albumID: task.albumID,
            albumTitle: task.albumName,
        )
    }

    /// A new entry for a playlist or Liked Songs, with its own row ID.
    var playlistEntry: PlaylistEntry {
        PlaylistEntry(
            trackID: trackID,
            title: title,
            artistName: artistName,
            albumID: albumID,
            albumTitle: albumTitle,
            artworkURL: artworkURL,
            durationMillis: durationMillis,
            trackNumber: trackNumber,
            lyrics: lyrics,
        )
    }

    /// The album page this song opens.
    var albumReference: AlbumReference {
        AlbumReference(
            albumID: albumID,
            songID: trackID,
            title: albumTitle ?? "",
            artistName: artistName,
            artwork: artworkURL.map { .legacyURL($0) },
        )
    }

    static func storableArtworkURL(_ artwork: Artwork?) -> String? {
        artwork?.storableURL
    }
}

nonisolated extension AlbumRef {
    /// An album of the library (the Albums tab, Search).
    init(_ album: AlbumGroup) {
        self.init(id: album.albumID, title: album.albumTitle, artistName: album.artistName, origin: .library)
    }

    /// A shelf cover on an artist page: a library album when one of its
    /// songs is downloaded.
    init(_ album: ResolvedArtistAlbum) {
        self.init(
            id: album.id,
            title: album.displayTitle,
            artistName: album.artistName,
            origin: album.isServerOnly ? .catalog : .library,
        )
    }

    /// An album only on the server (Search).
    init(_ album: CatalogAlbum) {
        self.init(id: album.id, title: album.attributes.name, artistName: album.attributes.artistName, origin: .catalog)
    }
}

extension PlaybackController {
    /// Likes or unlikes the song with the full entry its adapter built, so
    /// Liked Songs keeps its album (B2).
    @discardableResult
    func toggleLiked(_ song: SongRef) -> LikedToggleResult {
        toggleLiked(entry: song.playlistEntry)
    }

    /// Likes the songs not liked yet in one write and returns them, once
    /// each, or nil when Liked Songs could not be written.
    func like(_ songs: [SongRef]) -> [SongRef]? {
        guard let liked = like(entries: songs.map(\.playlistEntry)) else {
            return nil
        }
        var likedIDs = Set(liked.map(\.trackID))
        return songs.filter { likedIDs.remove($0.trackID) != nil }
    }
}
