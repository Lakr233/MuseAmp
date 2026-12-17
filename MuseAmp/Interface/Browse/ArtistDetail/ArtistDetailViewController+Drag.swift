//
//  ArtistDetailViewController+Drag.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

// The artist page drags its songs, and its shelf covers as albums (set up
// with the shelf). Nothing can be put on an artist, so the page refuses
// songs and lists; files dropped on it are imported (plan §7).

extension ArtistDetailViewController: UITableViewDragDelegate, UITableViewDropDelegate {
    func configureDragAndDrop() {
        tableView.dragInteractionEnabled = true
        tableView.dragDelegate = self
        tableView.dropDelegate = self
    }

    // MARK: Drag

    func tableView(_: UITableView, itemsForBeginning _: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let song = song(at: indexPath) else { return [] }
        return menus.dragItems(for: .song(SongRef(song)))
    }

    func tableView(
        _: UITableView,
        itemsForAddingTo session: UIDragSession,
        at indexPath: IndexPath,
        point _: CGPoint,
    ) -> [UIDragItem] {
        guard let song = song(at: indexPath) else { return [] }
        return menus.dragItems(for: .song(SongRef(song)), adding: session)
    }

    func tableView(_ tableView: UITableView, dragPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard song(at: indexPath) != nil else { return nil }
        return tableView.cellForRow(at: indexPath).map { MenuPreview.dragParameters(for: $0) }
    }

    // MARK: Drop

    func tableView(_: UITableView, canHandle session: UIDropSession) -> Bool {
        MenuHost.canHandleDrop(session.items)
    }

    func tableView(
        _: UITableView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath _: IndexPath?,
    ) -> UITableViewDropProposal {
        menus.tableDropProposal(session.items, onto: .refusing, isOwnDrag: isOwnDrag)
    }

    func tableView(_: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        menus.performDrop(coordinator.session.items, onto: .refusing, isOwnDrag: isOwnDrag)
    }

    /// Whether the drag started on this page: a song row, or a cover of
    /// one of its shelves.
    private var isOwnDrag: Bool {
        tableView.hasActiveDrag
            || tableView.visibleCells.contains { ($0 as? AlbumShelfCell)?.hasActiveDrag == true }
    }
}
