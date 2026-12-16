//
//  LibrarySongRow+App.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

/// The same adapters `AudioTrackRecord` has, for the narrow list row.
nonisolated extension LibrarySongRow {
    var playlistEntry: PlaylistEntry {
        PlaylistEntry(
            trackID: trackID,
            title: title,
            artistName: artistName,
            albumID: albumID,
            albumTitle: albumTitle,
            durationMillis: durationSeconds > 0 ? Int((durationSeconds * 1000).rounded()) : nil,
        )
    }

    func playbackTrack(paths: LibraryPaths) -> PlaybackTrack {
        PlaybackTrack(
            id: trackID,
            title: title,
            artistName: artistName,
            albumName: albumTitle.nilIfEmpty,
            albumID: albumID,
            artworkURL: paths.cachedArtworkURL(for: trackID),
            durationInSeconds: durationSeconds > 0 ? durationSeconds : nil,
            localFileURL: paths.absoluteAudioURL(for: relativePath),
        )
    }

    func exportItem(paths: LibraryPaths) -> SongExportItem {
        SongExportItem(
            sourceURL: paths.absoluteAudioURL(for: relativePath),
            artistName: artistName,
            title: title,
            trackID: trackID,
            albumID: albumID,
            albumName: albumTitle,
            artworkURL: nil,
        )
    }
}

extension SongRowContent {
    /// `pageArtistKey`: on one artist's page or song list, the subtitle
    /// leaves out that artist's name and keeps any other credit.
    init(song: LibrarySongRow, artworkURL: URL? = nil, pageArtistKey: String? = nil) {
        let seconds = Int(song.durationSeconds)
        let showsArtist = pageArtistKey.map { ArtistIdentity.key(for: song.artistName) != $0 } ?? true
        self.init(
            title: song.title.sanitizedTrackTitle,
            subtitle: [showsArtist ? song.artistName : "", song.albumTitle].joinedForDisplay,
            trailingText: seconds > 0 ? formattedDuration(seconds: seconds) : nil,
            artworkURL: artworkURL,
        )
    }
}
