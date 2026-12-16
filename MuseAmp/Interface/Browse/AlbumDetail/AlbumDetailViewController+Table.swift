//
//  AlbumDetailViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import UIKit

// MARK: - UITableViewDelegate

extension AlbumDetailViewController: UITableViewDelegate {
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

    func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard let track = row(at: indexPath)?.song,
              environment.downloadStore.isDownloaded(trackID: track.id)
        else { return nil }

        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, completion in
            self?.confirmDeleteTrack(track)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let track = row(at: indexPath)?.song else {
            return nil
        }
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.buildTrackMenu(for: track)
        }
    }

    func tableView(
        _: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        contextMenuTargetedPreview(for: configuration)
    }

    // MARK: Holding updates while the list is touched (UI 8, rule 3)

    func tableView(
        _: UITableView,
        willDisplayContextMenu _: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        model.beginHolding(.contextMenu)
    }

    func tableView(
        _: UITableView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?,
    ) {
        guard let animator else {
            model.endHolding(.contextMenu)
            return
        }
        animator.addCompletion { [weak self] in
            self?.model.endHolding(.contextMenu)
        }
    }

    func tableView(_: UITableView, willBeginEditingRowAt _: IndexPath) {
        model.beginHolding(.swipe)
    }

    func tableView(_: UITableView, didEndEditingRowAt _: IndexPath?) {
        model.endHolding(.swipe)
    }

    func scrollViewWillBeginDragging(_: UIScrollView) {
        model.beginHolding(.scrolling)
    }

    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            model.endHolding(.scrolling)
        }
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) {
        model.endHolding(.scrolling)
    }

    func scrollViewDidEndScrollingAnimation(_: UIScrollView) {
        model.endHolding(.scrolling)
    }

    func tableView(
        _: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        contextMenuTargetedPreview(for: configuration)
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
            await LibraryUI.handleTrackTap(
                playbackTrack,
                in: { downloadedAlbumPlaybackTracks() },
                source: .album(id: album.id),
                playbackController: environment.playbackController,
            )
        }
    }
}
