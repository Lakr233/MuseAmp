//
//  PlaylistDetailViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

// MARK: - UITableViewDelegate

extension PlaylistDetailViewController {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let item = dataSource.itemIdentifier(for: indexPath),
              case let .song(entryID, _) = item,
              let songs = playlist?.songs,
              let songIndex = songs.firstIndex(where: { $0.entryID == entryID })
        else { return }
        playSong(at: songIndex)
    }

    func tableView(_: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return false }
        if case .song = item {
            return true
        }
        return false
    }

    /// The song menu, named by the row's entry ID: a playlist can hold the
    /// same song twice.
    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let song = song(at: indexPath), let entryID = song.entryID else { return nil }
        return menus.contextMenu(.song(song), rowKey: entryID, playContext: playlistSongs)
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

    func tableView(
        _: UITableView,
        willDisplayContextMenu configuration: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        menus.contextMenuWillDisplay(configuration)
    }

    func tableView(
        _: UITableView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?,
    ) {
        menus.contextMenuWillEnd(animator: animator)
    }

    /// Remove from Playlist. A full swipe only opens its alert, so it stays
    /// on (plan §8.5).
    func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard let song = song(at: indexPath) else { return nil }
        return menus.trailingSwipe(.song(song))
    }

    func tableView(
        _: UITableView,
        targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath,
        toProposedIndexPath proposedDestinationIndexPath: IndexPath,
    ) -> IndexPath {
        guard let tracksSection = dataSource.snapshot().indexOfSection(.tracks) else {
            return sourceIndexPath
        }
        if proposedDestinationIndexPath.section < tracksSection {
            return IndexPath(row: 0, section: tracksSection)
        }
        if proposedDestinationIndexPath.section > tracksSection {
            let trackCount = dataSource.snapshot().numberOfItems(inSection: .tracks)
            return IndexPath(row: max(trackCount - 1, 0), section: tracksSection)
        }
        return proposedDestinationIndexPath
    }
}

// MARK: - Songs for the menus

extension PlaylistDetailViewController {
    func song(at indexPath: IndexPath) -> SongRef? {
        guard case let .song(entryID, _) = dataSource.itemIdentifier(for: indexPath),
              let entry = playlist?.songs.first(where: { $0.entryID == entryID })
        else { return nil }
        return SongRef(entry)
    }

    /// The playlist's songs, read when Play is tapped.
    var playlistSongs: @MainActor () -> [SongRef] {
        { [weak self] in self?.playlist?.songs.map(SongRef.init) ?? [] }
    }

    private func songPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        contextMenuTargetedPreview(for: configuration) { [weak self] itemID in
            guard let self, let entryID = itemID.rowKey,
                  let entry = playlist?.songs.first(where: { $0.entryID == entryID })
            else { return nil }
            return dataSource.indexPath(for: .song(entryID: entryID, trackID: entry.trackID))
        }
    }
}

// MARK: - UITableViewDragDelegate

extension PlaylistDetailViewController {
    func tableView(_: UITableView, itemsForBeginning _: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let item = dataSource.itemIdentifier(for: indexPath),
              case let .song(entryID, _) = item,
              let songs = playlist?.songs,
              let song = songs.first(where: { $0.entryID == entryID }),
              let exportItem = exportItem(for: song)
        else { return [] }

        let fileExtension = exportItem.sourceURL.pathExtension
        let fileName = fileExtension.isEmpty
            ? exportItem.preferredFileBaseName
            : "\(exportItem.preferredFileBaseName).\(fileExtension)"

        let provider = NSItemProvider()
        provider.suggestedName = fileName
        provider.registerFileRepresentation(
            forTypeIdentifier: "public.audio",
            fileOptions: [],
            visibility: .all,
        ) { completion in
            completion(exportItem.sourceURL, false, nil)
            return nil
        }

        let dragItem = UIDragItem(itemProvider: provider)
        dragItem.localObject = song
        return [dragItem]
    }
}
