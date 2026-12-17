//
//  AlbumDetailViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

// MARK: - UITableViewDelegate

extension AlbumDetailViewController {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let item = dataSource.itemIdentifier(for: indexPath),
              case let .track(id) = item,
              let index = rowIndex(forItemID: id),
              let selected = row(at: indexPath)
        else { return }
        // UI 7.3: what a tap does follows the row's mark.
        switch trackMark(for: selected.row) {
        case .downloading:
            openDownloads()
        case .failed:
            environment.downloadManager.retryFailed(trackID: selected.row.songID)
        case .none, .notDownloaded:
            playTrack(at: index)
        }
    }

    func tableView(_: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard let number = discNumber(forSection: section) else {
            return nil
        }
        let inset = tableView.traitCollection.horizontalSizeClass == .regular
            ? InterfaceStyle.Spacing.medium
            : 16
        return AlbumDiscHeaderView(number: number, inset: inset)
    }

    func tableView(_: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return false }
        if case .track = item {
            return true
        }
        return false
    }

    /// Delete from Library, for a downloaded song only.
    func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard let song = songRef(at: indexPath) else { return nil }
        return menus.trailingSwipe(.song(song))
    }

    /// The song menu, named by the row's item ID: the same song can show
    /// twice on an album.
    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard case let .track(id) = dataSource.itemIdentifier(for: indexPath),
              let song = songRef(at: indexPath)
        else {
            return nil
        }
        return menus.contextMenu(.song(song), rowKey: id, playContext: albumSongs)
    }

    func tableView(
        _: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        trackPreview(for: configuration)
    }

    // MARK: Holding updates while a row is swiped (UI 8, rule 3)

    func tableView(_: UITableView, willBeginEditingRowAt _: IndexPath) {
        model.beginHolding(.swipe)
    }

    func tableView(_: UITableView, didEndEditingRowAt _: IndexPath?) {
        model.endHolding(.swipe)
    }

    func tableView(
        _: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        trackPreview(for: configuration)
    }

    private func trackPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        contextMenuTargetedPreview(for: configuration) { [weak self] itemID in
            itemID.rowKey.flatMap { self?.dataSource.indexPath(for: .track(id: $0)) }
        }
    }

    // MARK: Songs for the menus

    func songRef(at indexPath: IndexPath) -> SongRef? {
        row(at: indexPath).map { songRef(for: $0.song) }
    }

    /// The page's album, so a song saved or liked from here keeps it.
    func songRef(for song: CatalogSong) -> SongRef {
        SongRef(
            song,
            albumID: album.id.nilIfEmpty ?? reference.albumID,
            albumName: song.attributes.albumName ?? album.attributes.name,
        )
    }

    /// The album's songs, read when Play is tapped.
    var albumSongs: @MainActor () -> [SongRef] {
        { [weak self] in
            guard let self else { return [] }
            return tracks.map(songRef(for:))
        }
    }

    func playTrack(at index: Int) {
        guard tracks.indices.contains(index) else { return }
        let track = tracks[index]
        guard let playbackTrack = downloadedPlaybackTrack(for: track) else {
            presentDownloadTrackAlert(for: track)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await environment.playbackController.performPrimaryAction(
                on: playbackTrack,
                in: { downloadedAlbumPlaybackTracks() },
                source: .album(id: album.id),
            )
        }
    }
}
