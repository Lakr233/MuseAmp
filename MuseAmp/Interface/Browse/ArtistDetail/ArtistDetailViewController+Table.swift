//
//  ArtistDetailViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

extension ArtistDetailViewController {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let song = song(at: indexPath) else { return }
        playSong(song)
    }

    func tableView(_: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        song(at: indexPath) != nil
    }

    /// Delete from Library, as in Songs: every song listed here is in the
    /// library.
    func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard let song = song(at: indexPath) else { return nil }
        return menus.trailingSwipe(.song(SongRef(song)))
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let song = song(at: indexPath) else { return nil }
        return menus.contextMenu(.song(SongRef(song)), rowKey: song.trackID, playContext: shownSongs)
    }

    func tableView(
        _: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        songPreview(for: configuration)
    }

    func tableView(
        _: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        songPreview(for: configuration)
    }

    private func songPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        contextMenuTargetedPreview(for: configuration) { [weak self] itemID in
            itemID.rowKey.flatMap { self?.dataSource?.indexPath(for: .song(id: $0)) }
        }
    }

    /// The songs the page lists, read when Play is tapped.
    var shownSongs: @MainActor () -> [SongRef] {
        { [weak self] in self?.artist.songs.map(SongRef.init) ?? [] }
    }

    // MARK: Rows

    func song(at indexPath: IndexPath) -> LibrarySongRow? {
        guard let item = dataSource?.itemIdentifier(for: indexPath), case let .song(id) = item else {
            return nil
        }
        return songsByID[id]
    }

    /// A song plays within the songs the page lists, as in Songs.
    func playSong(_ song: LibrarySongRow) {
        let paths = environment.paths
        let shown = artist.songs
        Task { @MainActor [weak self] in
            guard let self else { return }
            await environment.playbackController.performPrimaryAction(
                on: song.playbackTrack(paths: paths),
                in: { shown.map { $0.playbackTrack(paths: paths) } },
                source: playbackSource,
            )
        }
    }

    var playbackSource: PlaybackSource {
        .adHoc(name: artist.displayName)
    }
}
