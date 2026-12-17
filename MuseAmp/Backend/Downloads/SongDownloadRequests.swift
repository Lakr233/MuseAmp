//
//  SongDownloadRequests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

/// The download requests the download App Intents submit for a playlist's
/// or an album's songs. The pages build theirs through `MenuHost`
/// (`downloadAll`), which signs covers from the cover art ID and skips a
/// song whose album the server cannot name; the playlist requests here
/// still use the stored cover and "unknown" (a follow-up).
enum SongDownloadRequests {
    /// One request per playlist song. A song whose album is not known asks
    /// the server for it; without an answer it keeps what the playlist
    /// stored, else "unknown".
    static func playlist(_ entries: [PlaylistEntry], apiClient: APIClient) async -> [SongDownloadRequest] {
        let apiBaseURL = apiClient.baseURL
        return await withTaskGroup(of: SongDownloadRequest.self) { group in
            for entry in entries {
                group.addTask {
                    let albumID = await Self.albumID(for: entry, apiClient: apiClient)
                    return entry.downloadRequest(
                        albumID: albumID ?? "unknown",
                        apiBaseURL: apiBaseURL,
                    )
                }
            }
            var results: [SongDownloadRequest] = []
            for await request in group {
                results.append(request)
            }
            return results
        }
    }

    static func albumID(for entry: PlaylistEntry, apiClient: APIClient) async -> String? {
        if let albumID = entry.albumID, albumID.isKnownAlbumID {
            return albumID
        }
        guard let resolved = try? await apiClient.song(id: entry.trackID) else {
            return entry.albumID
        }
        return resolved.relationships?.albums?.data.first?.id.nilIfEmpty
    }

    /// One request per album row, with the texts and cover the album page
    /// gives the same row (`AlbumDetailViewController.catalogSong`): the
    /// row's artist else the album's, the song's own cover else the
    /// server song's, else the album's.
    static func album(_ album: ResolvedAlbum, apiClient: APIClient) -> [SongDownloadRequest] {
        let albumID = album.albumID ?? ""
        let albumArtwork = AlbumDetailViewController.catalogArtwork(album.artwork, apiClient: apiClient)
        return album.tracks.map { row in
            let artwork = AlbumDetailViewController.catalogArtwork(row.artwork, apiClient: apiClient)
                ?? AlbumDetailViewController.catalogArtwork(
                    ArtworkReference(artwork: row.catalogSong?.attributes.artwork),
                    apiClient: apiClient,
                )
                ?? albumArtwork
            return SongDownloadRequest(
                trackID: row.songID,
                albumID: albumID,
                title: row.title,
                artistName: row.artistName.nilIfEmpty ?? album.displayArtistLine,
                albumName: album.displayTitle,
                artworkURL: apiClient.mediaURL(from: artwork?.url, width: 600, height: 600),
            )
        }
    }
}

extension DownloadManager {
    /// Whether `submitRequests` would queue the song now: it is not queued,
    /// not downloaded, and has no download record other than a failed one.
    func wouldQueue(trackID: String) -> Bool {
        guard tasks[trackID] == nil, !downloadStore.isDownloaded(trackID: trackID) else {
            return false
        }
        guard let record = downloadStore.record(trackID: trackID) else {
            return true
        }
        return record.status == .failed
    }
}
