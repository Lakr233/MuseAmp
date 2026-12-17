//
//  PlaylistDetailViewController+Actions.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

extension PlaylistDetailViewController {
    func showRenameAlert() {
        TextInputAlertPresenter.present(
            on: self,
            title: String(localized: "Rename Playlist"),
            message: String(localized: "Enter a new name for this playlist."),
            placeholder: String(localized: "Playlist Name"),
            text: playlist?.name ?? "",
        ) { [weak self] name in
            guard let self else { return }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            store.renamePlaylist(id: playlistID, name: trimmed)
            title = trimmed
        }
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

    /// Forwards to the host, so the page's Download All signs each cover
    /// as the row menu's does (review-p3 M6). Songs here already are left
    /// out before any server lookup.
    func downloadAllSongs() async {
        guard let playlist else {
            AppLog.warning(self, "downloadAllSongs missing playlist playlistID=\(playlistID)")
            return
        }
        let downloaded = environment.downloadStore.downloadedTrackIDs(among: playlist.songs.map(\.trackID))
        let songs = playlist.songs.filter { !downloaded.contains($0.trackID) }.map(SongRef.init)
        await menus.downloadAll(songs, album: nil)
    }

    /// The host forwards the tap to the player, or offers the download:
    /// playback never falls back to another song in the playlist.
    func playSong(at index: Int) {
        guard let playlist,
              playlist.songs.indices.contains(index)
        else { return }
        let entry = playlist.songs[index]
        let allTracks = playlistPlaybackTracks()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await menus.performPrimaryAction(
                on: SongRef(entry),
                as: allTracks[index],
                at: index,
                in: { allTracks },
                start: .playList,
            )
        }
    }

    func playlistPlaybackTracks() -> [PlaybackTrack] {
        playlist?.songs.map(playbackTrack(for:)) ?? []
    }

    func confirmRemoveDuplicateSongs() {
        let duplicateCount = store.duplicateSongCount(in: playlistID)
        guard duplicateCount > 0 else { return }
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Remove Duplicates"),
            message: String(localized: "Remove \(duplicateCount) duplicate songs from this playlist? The first added copy of each song is kept."),
            confirmTitle: String(localized: "Remove"),
            confirmStyle: .destructive,
        ) { [weak self] in
            guard let self else { return }
            store.removeDuplicateSongs(in: playlistID)
        }
    }

    func removeSongFromPlaylist(_ song: PlaylistEntry) {
        guard playlist?.songs.contains(where: { $0.entryID == song.entryID }) == true else { return }
        // The store's change notification updates the rows and the cover.
        store.removeSong(entryID: song.entryID, from: playlistID)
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

    /// The resolver prefers the library's album for a downloaded song.
    func openAlbum(for entry: PlaylistEntry) {
        menus.navigator.open(.album(AlbumReference(entry: entry)))
    }

    func generatedCoverImage(for playlist: Playlist, sideLength: CGFloat, shuffled: Bool = false) async -> UIImage? {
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
