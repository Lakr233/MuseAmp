//
//  PlaybackTrack.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

nonisolated struct PlaybackTrack: Identifiable, Hashable {
    let id: String
    let title: String
    let artistName: String
    let albumName: String?
    let albumID: String?
    let artworkURL: URL?
    let durationInSeconds: TimeInterval?
    let localFileURL: URL?

    init(
        id: String,
        title: String,
        artistName: String,
        albumName: String? = nil,
        albumID: String? = nil,
        artworkURL: URL? = nil,
        durationInSeconds: TimeInterval? = nil,
        localFileURL: URL? = nil,
    ) {
        self.id = id
        self.title = title
        self.artistName = artistName
        self.albumName = albumName
        self.albumID = albumID
        self.artworkURL = artworkURL
        self.durationInSeconds = durationInSeconds
        self.localFileURL = localFileURL
    }

    /// What a playlist or Liked Songs stores for this track. The album is
    /// kept so the saved song still opens its album. The artwork URL is
    /// not: it is a file on this device or a signed server URL, and the
    /// library shows the cover by track ID.
    var playlistEntry: PlaylistEntry {
        PlaylistEntry(
            trackID: id,
            title: title,
            artistName: artistName,
            albumID: albumID,
            albumTitle: albumName,
            durationMillis: durationInSeconds.map { Int(($0 * 1000).rounded()) },
        )
    }
}

extension PlaylistEntry {
    func playbackTrack(apiClient: APIClient) -> PlaybackTrack {
        PlaybackTrack(
            id: trackID,
            title: title,
            artistName: artistName,
            albumName: albumTitle,
            albumID: albumID,
            artworkURL: apiClient.mediaURL(from: artworkURL, width: 600, height: 600),
            durationInSeconds: durationMillis.map { TimeInterval($0) / 1000 },
        )
    }
}
