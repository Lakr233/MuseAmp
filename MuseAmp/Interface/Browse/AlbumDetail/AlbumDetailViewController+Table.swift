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
        if isEditing {
            menus.selectionDidChange()
            return
        }
        tableView.deselectRow(at: indexPath, animated: true)
        guard let item = dataSource.itemIdentifier(for: indexPath),
              case let .track(id) = item,
              let index = rowIndex(forItemID: id)
        else { return }
        // UI 7.3: the host plays the song, or, without a file, retries a
        // failed download, opens Downloads for one under way, or offers it.
        playTrack(at: index)
    }

    func tableView(_: UITableView, didDeselectRowAt _: IndexPath) {
        if isEditing {
            menus.selectionDidChange()
        }
    }

    /// A two-finger pan over the songs starts Select mode (shared with the
    /// library lists through the host).
    func tableView(_: UITableView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        menus.beginsSelectionOnTwoFingerPan(overRow: songRef(at: indexPath) != nil)
    }

    func tableView(_: UITableView, didBeginMultipleSelectionInteractionAt _: IndexPath) {
        menus.twoFingerPanDidBegin()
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

    /// Delete from Library, for a downloaded song only. Every song row can
    /// be edited (Select mode), so a row with no swipe gets an empty one,
    /// never the system's Delete (review-p4 M3).
    func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard let song = songRef(at: indexPath) else { return nil }
        guard !isEditing else { return MenuHost.noSwipe }
        return menus.trailingSwipe(.song(song)) ?? MenuHost.noSwipe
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
        guard isEditing else {
            return menus.contextMenu(.song(song), rowKey: id, playContext: albumSongs)
        }
        // Select mode: a selected row shows the selection's menu, an
        // unselected one nothing (plan §8.1).
        guard tableView.indexPathsForSelectedRows?.contains(indexPath) == true,
              let selection = currentSelection()
        else { return nil }
        return menus.selectionContextMenu(selection, rowKey: id)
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
        row(at: indexPath).map { songRef(for: $0.song, row: $0.row) }
    }

    /// The page's album, so a song saved or liked from here keeps it. A
    /// row of the library brings its file, so the host plays, exports or
    /// deletes it without looking it up.
    func songRef(for song: CatalogSong, row: ResolvedAlbumTrack?) -> SongRef {
        var ref = SongRef(
            song,
            albumID: album.id.nilIfEmpty ?? reference.albumID,
            albumName: song.attributes.albumName ?? album.attributes.name,
        )
        ref.relativePath = row?.localRecord?.relativePath.nilIfEmpty
        return ref
    }

    /// The album's songs in row order, read when Play is tapped.
    var albumSongs: @MainActor () -> [SongRef] {
        { [weak self] in
            guard let self else { return [] }
            return tracks.indices.map { index in
                self.songRef(for: self.tracks[index], row: self.rows.indices.contains(index) ? self.rows[index] : nil)
            }
        }
    }

    /// The host plays the tapped song within the album's downloaded songs,
    /// or offers the download (review-p3 L5: the page builds no tracks).
    func playTrack(at index: Int) {
        guard tracks.indices.contains(index) else { return }
        let song = songRef(for: tracks[index], row: rows.indices.contains(index) ? rows[index] : nil)
        let songs = albumSongs
        Task { @MainActor [weak self] in
            guard let self else { return }
            await menus.performPrimaryAction(on: song, in: { menus.playableTracks(for: songs()) })
        }
    }
}
