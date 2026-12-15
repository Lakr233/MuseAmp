//
//  SongsViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

extension SongsViewController {
    func buildTrailingSwipeActions(for item: LibraryListItem) -> UISwipeActionsConfiguration? {
        guard let track = tracksByID[item.identifier] else { return nil }
        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, completion in
            self?.confirmDeleteTrack(track)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    func playTrack(_ track: AudioTrackRecord) async {
        await LibraryUI.handleTrackTap(
            track.playbackTrack(paths: environment.paths),
            in: { visiblePlaybackTracks() },
            source: .library,
            playbackController: environment.playbackController,
        )
    }

    func confirmDeleteTrack(_ track: AudioTrackRecord) {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Delete Song"),
            message: String(localized: "Delete \"\(track.title)\" from your saved songs? This cannot be undone."),
            confirmTitle: String(localized: "Delete Song"),
        ) { [weak self] in
            guard let self else { return }
            environment.libraryDatabase.removeTrack(trackID: track.trackID)
            environment.playbackController.removeTracksFromQueue(trackIDs: [track.trackID])
            reloadTracks()
        }
    }

    func buildContextMenu(for track: AudioTrackRecord) -> UIMenu? {
        let entry = track.playbackTrack(paths: environment.paths).playlistEntry
        let repairAction = LibraryUI.repairArtworkAction(
            for: track,
            on: self,
            repairService: environment.trackArtworkRepairService,
        )
        let deleteAction = UIAction(
            title: String(localized: "Delete Song"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive,
        ) { [weak self] _ in
            self?.confirmDeleteTrack(track)
        }

        return menus.songContext.menu(
            title: track.title,
            for: entry,
            configuration: .init(
                availablePlaylists: { [weak self] in self?.environment.playlistStore.playlists ?? [] },
                showInAlbum: { [weak self] in
                    self?.menus.albumNavigation.pushAlbumDetail(songID: track.trackID, albumID: track.albumID)
                },
                exportItems: { [weak self] in
                    guard let self else { return [] }
                    return [track.exportItem(paths: environment.paths)]
                },
                primaryActions: menus.playback.songPrimaryActions(
                    trackProvider: { [weak self] in
                        guard let self else { return nil }
                        return track.playbackTrack(paths: environment.paths)
                    },
                    queueProvider: { [weak self] in self?.visiblePlaybackTracks() ?? [] },
                    sourceProvider: { .library },
                ),
                secondaryActions: repairAction.map { [$0] } ?? [],
                destructiveActions: [deleteAction],
            ),
        )
    }
}
