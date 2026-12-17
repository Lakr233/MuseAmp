//
//  MenuHost+Pages.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Combine
import ConfigurableKit
import MuseAmpDatabaseKit
import UIKit

// The verbs of the pages' "…" and of Select mode. What only the screen can
// do (its Select mode, order, Reorder mode and cover) goes to it through
// `pageHandler`; everything else is carried out here, so the screens only
// say what they show.

extension MenuHost {
    // MARK: The screen's own state

    func pageCommand(_ command: MenuPageCommand) {
        guard let pageHandler else {
            AppLog.warning(self, "pageCommand skipped: no page handler")
            return
        }
        pageHandler.performPageCommand(command)
    }

    // MARK: Select mode by two-finger pan

    // UITableView's multiple-selection interaction: a two-finger pan over
    // the rows selects the rows it passes. Every list with a Select mode
    // answers its delegate calls with these two, so the pan starts that
    // Select mode and nothing else, and a list without one never starts it.

    /// `tableView(_:shouldBeginMultipleSelectionInteractionAt:)`: true over
    /// a row (`isRow`) of a page with a Select mode.
    func beginsSelectionOnTwoFingerPan(overRow isRow: Bool) -> Bool {
        isRow && place.hasSelectMode && pageHandler != nil
    }

    /// `tableView(_:didBeginMultipleSelectionInteractionAt:)`: Select mode
    /// starts, with Done and the selection's "…"; the pan selects the rows.
    func twoFingerPanDidBegin() {
        guard !place.isSelecting else {
            return
        }
        pageCommand(.select)
    }

    // MARK: Create

    func importSongs() {
        audioImport?.presentPicker()
    }

    /// The Playlists list reloads by itself on `playlistsDidChange`.
    func importPlaylist() {
        playlistTransfer.presentImportPicker()
    }

    /// Songs picked at random from the library, named "Random yyyyMMdd" as
    /// before, in one write. The library is read off the main thread.
    func newRandomPlaylist(count: Int) {
        Task { @MainActor [weak self, database = environment.databaseManager] in
            let tracks: [AudioTrackRecord]
            do {
                tracks = try await database.read { try $0.allTracks() }
            } catch {
                AppLog.error("MenuHost", "newRandomPlaylist failed to read tracks error=\(error)")
                PlaylistFeedbackPresenter.presentFailure()
                return
            }
            guard let self else { return }
            guard !tracks.isEmpty else {
                AppLog.warning(self, "newRandomPlaylist skipped: no songs in the library")
                PlaylistFeedbackPresenter.presentFailure()
                return
            }
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd"
            let songs = Array(tracks.shuffled().prefix(count)).map(SongRef.init)
            let playlist = environment.playlistStore.createPlaylist(
                name: "Random \(formatter.string(from: Date()))",
                songs: songs.map(\.playlistEntry),
            )
            PlaylistFeedbackPresenter.presentAdded(songs, to: playlist.name)
        }
    }

    // MARK: Refresh

    /// Scans the saved songs again, then the screen reloads.
    func refreshLibrary() {
        guard let viewController else {
            return
        }
        ProgressActionPresenter.run(
            on: viewController,
            title: String(localized: "Refreshing Library"),
            message: String(localized: "Scanning saved songs..."),
            action: { [database = environment.libraryDatabase] in _ = try await database.syncLibrary() },
            completion: { [weak self] in self?.onLibraryChange?() },
        )
    }

    /// Asks the server for the playlist's songs again.
    func refreshPlaylist(_ id: UUID) {
        guard let viewController, environment.playlistStore.playlist(for: id)?.songs.isEmpty == false else {
            return
        }
        let store = environment.playlistStore
        let resolver = environment.libraryResolver
        ProgressActionPresenter.run(
            on: viewController,
            title: String(localized: "Refreshing"),
            message: String(localized: "Fetching latest song data..."),
            action: {
                await store.refreshSongs(in: id) { ids in
                    await resolver.refreshSongs(ids: ids)
                }
            },
            onSuccess: { [weak self] updated in
                AppLog.info("MenuHost", "refreshPlaylist completed id=\(id.uuidString) updated=\(updated)")
                self?.onLibraryChange?()
            },
            onFailure: { _ in },
        )
    }

    // MARK: Downloads

    func pauseAllDownloads(_ pause: Bool) {
        let manager = environment.downloadManager
        if pause {
            manager.pauseAll()
        } else {
            manager.resumeAll()
        }
    }

    func allowCellularForAllDownloads() {
        let manager = environment.downloadManager
        for task in manager.tasksPublisher.value where task.state == .waitingForNetwork {
            manager.allowCellularDownload(trackID: task.trackID)
        }
    }

    func retryFailedDownloads() {
        let manager = environment.downloadManager
        for task in manager.tasksPublisher.value where task.state == .failed {
            manager.retryFailed(trackID: task.trackID)
        }
    }

    func setConcurrentDownloads(_ count: Int) {
        ConfigurableKit.set(value: count, forKey: AppPreferences.maxConcurrentDownloadsKey)
    }

    func cancelAllDownloads() {
        environment.downloadManager.cancelAllTasks()
    }

    // MARK: Search

    func removeSearch(_ query: String) {
        environment.searchSession.removeHistory(query)
    }

    func clearSearches() {
        environment.searchSession.clearHistory()
    }

    // MARK: Playlists

    /// One write for all of them; Liked Songs is never deleted (B6).
    func deletePlaylists(_ ids: [UUID]) {
        let ids = ids.filter { $0 != Playlist.likedSongsPlaylistID }
        guard !ids.isEmpty else {
            return
        }
        environment.playlistStore.deletePlaylists(ids: ids)
        pageCommand(.endSelecting)
    }
}
