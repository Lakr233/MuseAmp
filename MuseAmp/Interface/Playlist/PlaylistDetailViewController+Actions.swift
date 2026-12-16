//
//  PlaylistDetailViewController+Actions.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AlertController
import MuseAmpDatabaseKit
import UIKit

extension PlaylistDetailViewController {
    func showRenameAlert() {
        let alert = AlertInputViewController(
            title: "Rename Playlist",
            message: "Enter a new name for this playlist.",
            placeholder: "Playlist Name",
            text: playlist?.name ?? "",
        ) { [weak self] name in
            guard let self else { return }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            store.renamePlaylist(id: playlistID, name: trimmed)
            title = trimmed
        }
        present(alert, animated: true)
    }

    func showImagePicker() {
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.allowsEditing = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func refreshPlaylistSongs() {
        guard let playlist, !playlist.songs.isEmpty else { return }
        ProgressActionPresenter.run(
            on: self,
            title: String(localized: "Refreshing"),
            message: String(localized: "Fetching latest song data..."),
            action: { [store, playlistID, resolver = environment.libraryResolver] in
                await store.refreshSongs(in: playlistID) { ids in
                    await resolver.refreshSongs(ids: ids)
                }
            },
            onSuccess: { [weak self] updated in
                guard let self else { return }
                refreshDownloadStateUI()
                AppLog.info(self, "refreshPlaylistSongs completed playlistID=\(playlistID) updated=\(updated)")
            },
            onFailure: { _ in },
        )
    }

    func downloadAllSongs() async {
        guard let playlist else {
            AppLog.warning(self, "downloadAllSongs missing playlist playlistID=\(playlistID)")
            return
        }

        let apiClient = environment.apiClient
        let apiBaseURL = apiClient.baseURL
        let requests = await withTaskGroup(of: SongDownloadRequest.self) { group in
            for entry in playlist.songs {
                group.addTask {
                    let albumID = await self.resolvedAlbumID(for: entry, apiClient: apiClient)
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

        guard !requests.isEmpty else {
            AppLog.warning(self, "downloadAllSongs no requests to submit playlistID=\(playlistID)")
            return
        }
        let result = environment.downloadManager.submitRequests(requests)
        AppLog.info(self, "downloadAllSongs submit result queued=\(result.queued) skipped=\(result.skipped) playlistID=\(playlistID)")
        DownloadSubmissionFeedbackPresenter.present(result)
        updateOptionsMenu()
    }

    func playSong(at index: Int) {
        guard let playlist,
              playlist.songs.indices.contains(index)
        else { return }
        let track = playbackTrack(for: playlist.songs[index])
        let allTracks = playlistPlaybackTracks()
        let startIndex = allTracks.firstIndex(of: track) ?? 0
        Task { @MainActor in
            await environment.playbackController.play(
                tracks: allTracks,
                startAt: startIndex,
                source: .playlist(playlistID),
            )
        }
    }

    func playlistPlaybackTracks() -> [PlaybackTrack] {
        playlist?.songs.map(playbackTrack(for:)) ?? []
    }

    func availableTargetPlaylists(for entry: PlaylistEntry) -> [Playlist] {
        store.playlists.filter { playlist in
            playlist.id != playlistID && !playlist.songs.contains { $0.trackID == entry.trackID }
        }
    }

    func confirmRemove(song: PlaylistEntry) {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Move Out Song"),
            message: String(localized: "Move \"\(song.title)\" out of this playlist?"),
            confirmTitle: String(localized: "Move Out"),
        ) { [weak self] in
            self?.removeSongFromPlaylist(song)
        }
    }

    func confirmDeleteSong(_ song: PlaylistEntry) {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Delete Song"),
            message: String(localized: "Delete \"\(song.title)\" from your saved songs? This cannot be undone."),
            confirmTitle: String(localized: "Delete Song"),
        ) { [weak self] in
            guard let self else { return }
            environment.libraryDatabase.removeTrack(trackID: song.trackID)
            environment.playbackController.removeTracksFromQueue(trackIDs: [song.trackID])
            removeSongFromPlaylist(song)
        }
    }

    func confirmRemoveDuplicateSongs() {
        let duplicateCount = store.duplicateSongCount(in: playlistID)
        guard duplicateCount > 0 else { return }
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Remove Duplicates"),
            message: String(localized: "Remove \(duplicateCount) duplicate songs from this playlist? The first added copy of each song is kept."),
            confirmTitle: String(localized: "Remove"),
        ) { [weak self] in
            guard let self else { return }
            store.removeDuplicateSongs(in: playlistID)
        }
    }

    func removeSongFromPlaylist(_ song: PlaylistEntry) {
        guard playlist?.songs.contains(where: { $0.entryID == song.entryID }) == true else { return }
        store.removeSong(entryID: song.entryID, from: playlistID)

        var snapshot = dataSource.snapshot()
        snapshot.deleteItems([.song(entryID: song.entryID, trackID: song.trackID)])
        dataSource.apply(snapshot, animatingDifferences: true)
        populateHeader()
    }

    func exportItem(for entry: PlaylistEntry) -> SongExportItem? {
        guard let track = environment.libraryDatabase.trackOrNil(byID: entry.trackID) else { return nil }
        return track.exportItem(
            paths: environment.paths,
            displayArtist: entry.artistName,
            displayTitle: entry.title,
            displayAlbumName: entry.albumTitle,
            artworkURL: entry.artworkURL.flatMap { environment.apiClient.mediaURL(from: $0, width: 600, height: 600) },
        )
    }

    func openAlbum(for entry: PlaylistEntry) {
        let localTrack = environment.libraryDatabase.trackOrNil(byID: entry.trackID)
        let albumID = localTrack.flatMap { $0.albumID.isKnownAlbumID ? $0.albumID : nil } ?? entry.albumID
        menus.albumNavigation.pushAlbumDetail(
            songID: entry.trackID,
            albumID: albumID,
            albumName: localTrack?.albumTitle.nilIfEmpty ?? entry.albumTitle ?? "",
            artistName: localTrack?.artistName.nilIfEmpty ?? entry.artistName,
        )
    }

    func resolvedAlbumID(for entry: PlaylistEntry, apiClient: APIClient) async -> String? {
        if let albumID = entry.albumID, albumID.isKnownAlbumID {
            return albumID
        }
        guard let resolved = try? await apiClient.song(id: entry.trackID) else {
            return entry.albumID
        }
        return resolved.relationships?.albums?.data.first?.id.nilIfEmpty
    }

    func generatedCoverImage(for playlist: Playlist, sideLength: CGFloat, shuffled: Bool = false) async -> UIImage {
        await environment.playlistCoverArtworkCache.cachedOrRenderedImage(
            for: playlist,
            sideLength: sideLength,
            scale: UIScreen.main.scale,
            shuffled: shuffled,
            paths: environment.paths,
            apiBaseURL: environment.apiClient.baseURL,
        )
    }
}
