//
//  AppModelAdapters.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

nonisolated extension AudioTrackRecord {
    var playlistEntry: PlaylistEntry {
        PlaylistEntry(
            trackID: trackID,
            title: title,
            artistName: artistName,
            albumID: albumID,
            albumTitle: albumTitle,
            durationMillis: durationSeconds > 0 ? Int((durationSeconds * 1000).rounded()) : nil,
            trackNumber: trackNumber,
        )
    }

    func catalogSong(artwork: Artwork? = nil) -> CatalogSong {
        let attributes = CatalogSongAttributes(
            name: title,
            artistName: artistName,
            albumName: albumTitle.nilIfEmpty,
            durationInMillis: durationSeconds > 0 ? Int((durationSeconds * 1000).rounded()) : nil,
            trackNumber: trackNumber,
            discNumber: discNumber,
            releaseDate: releaseDate,
            composerName: composerName,
            hasLyrics: hasEmbeddedLyrics,
            artwork: artwork,
        )
        return CatalogSong(
            id: trackID,
            type: "songs",
            href: nil,
            attributes: attributes,
            relationships: nil,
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

    func exportItem(
        paths: LibraryPaths,
        displayArtist: String? = nil,
        displayTitle: String? = nil,
        displayAlbumName: String? = nil,
        artworkURL: URL? = nil,
    ) -> SongExportItem {
        SongExportItem(
            sourceURL: paths.absoluteAudioURL(for: relativePath),
            artistName: displayArtist ?? artistName,
            title: displayTitle ?? title,
            trackID: trackID,
            albumID: albumID,
            albumName: displayAlbumName ?? albumTitle,
            artworkURL: artworkURL,
        )
    }
}

extension CatalogSong {
    nonisolated func playlistEntry(
        albumID: String? = nil,
        albumName: String? = nil,
    ) -> PlaylistEntry {
        PlaylistEntry(
            trackID: id,
            title: attributes.name,
            artistName: attributes.artistName,
            albumID: albumID ?? relationships?.albums?.data.first?.id,
            albumTitle: albumName ?? attributes.albumName,
            artworkURL: attributes.artwork?.storableURL,
            durationMillis: attributes.durationInMillis,
            trackNumber: attributes.trackNumber,
        )
    }

    func downloadRequest(
        albumID: String,
        apiClient: APIClient,
    ) -> SongDownloadRequest {
        SongDownloadRequest(
            trackID: id,
            albumID: albumID,
            title: attributes.name,
            artistName: attributes.artistName,
            albumName: attributes.albumName,
            artworkURL: apiClient.mediaURL(from: attributes.artwork?.url, width: 600, height: 600),
        )
    }
}

extension PlaylistEntry {
    nonisolated func downloadRequest(albumID: String, apiBaseURL: URL?) -> SongDownloadRequest {
        SongDownloadRequest(
            trackID: trackID,
            albumID: albumID,
            title: title,
            artistName: artistName,
            albumName: albumTitle,
            artworkURL: APIClient.resolveMediaURL(artworkURL, width: 600, height: 600, baseURL: apiBaseURL),
        )
    }
}
