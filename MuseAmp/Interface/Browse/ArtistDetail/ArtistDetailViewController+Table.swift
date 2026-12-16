//
//  ArtistDetailViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

extension ArtistDetailViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let song = song(at: indexPath) else { return }
        playSong(song)
    }

    func tableView(_: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        song(at: indexPath) != nil
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let song = song(at: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.songMenu(for: song)
        }
    }

    func tableView(
        _: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        contextMenuTargetedPreview(for: configuration)
    }

    func tableView(
        _: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        contextMenuTargetedPreview(for: configuration)
    }

    // MARK: Holding updates while the page is touched (UI 8, rule 3)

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
            await LibraryUI.handleTrackTap(
                song.playbackTrack(paths: paths),
                in: { shown.map { $0.playbackTrack(paths: paths) } },
                source: playbackSource,
                playbackController: environment.playbackController,
            )
        }
    }

    var playbackSource: PlaybackSource {
        .adHoc(name: artist.displayName)
    }
}
