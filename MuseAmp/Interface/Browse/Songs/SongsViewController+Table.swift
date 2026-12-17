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
        guard let track = songsByID[item.identifier] else { return nil }
        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, completion in
            self?.confirmDeleteTrack(track)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    func playSong(_ track: LibrarySongRow) async {
        await LibraryUI.handleTrackTap(
            track.playbackTrack(paths: environment.paths),
            in: { visiblePlaybackTracks() },
            source: .library,
            playbackController: environment.playbackController,
        )
    }

    func confirmDeleteTrack(_ track: LibrarySongRow) {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Delete Song"),
            message: String(localized: "Delete \"\(track.title)\" from your saved songs? This cannot be undone."),
            confirmTitle: String(localized: "Delete Song"),
            confirmStyle: .destructive,
        ) { [weak self] in
            guard let self else { return }
            environment.libraryDatabase.removeTrack(trackID: track.trackID)
            environment.playbackController.removeTracksFromQueue(trackIDs: [track.trackID])
            reloadTracks()
        }
    }

    func buildContextMenu(for track: LibrarySongRow) -> UIMenu? {
        let entry = track.playbackTrack(paths: environment.paths).playlistEntry
        // The repair flow needs the full record; one row by primary key.
        let repairAction = LibraryUI.repairArtworkAction(
            forTrackID: track.trackID,
            on: self,
            environment: environment,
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
                    self?.menus.navigator.open(.album(AlbumReference(songRow: track)))
                },
                goToArtist: ArtistMenuProvider.goToArtist(
                    forTrackID: track.trackID,
                    artistName: track.artistName,
                    excluding: artist?.key,
                    environment: environment,
                ) { [weak self] artist in
                    self?.menus.navigator.open(.artist(artist))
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
