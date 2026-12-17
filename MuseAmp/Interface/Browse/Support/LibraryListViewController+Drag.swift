//
//  LibraryListViewController+Drag.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

// Drag and drop for the Albums, Artists, Songs and Playlists lists. Each
// list says what its rows are (`dragSubject(for:)`) and what a drop lands
// on (`dropTarget(for:)`); the host builds, proposes and carries out the
// rest (plan §7).

extension LibraryListViewController: UITableViewDragDelegate, UITableViewDropDelegate {
    func configureDragAndDrop() {
        tableView.dragInteractionEnabled = true
        tableView.dragDelegate = self
        tableView.dropDelegate = self
        tableView.isSpringLoaded = true
    }

    // MARK: Drag

    func tableView(_: UITableView, itemsForBeginning _: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let subject = dragSubject(at: indexPath) else { return [] }
        return menus.dragItems(for: subject, selection: selectedSubjects())
    }

    func tableView(
        _: UITableView,
        itemsForAddingTo session: UIDragSession,
        at indexPath: IndexPath,
        point _: CGPoint,
    ) -> [UIDragItem] {
        guard let subject = dragSubject(at: indexPath) else { return [] }
        return menus.dragItems(for: subject, adding: session)
    }

    func tableView(_ tableView: UITableView, dragPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        tableView.cellForRow(at: indexPath).map { MenuPreview.dragParameters(for: $0) }
    }

    private func dragSubject(at indexPath: IndexPath) -> MenuSubject? {
        dataSource.itemIdentifier(for: indexPath).flatMap(dragSubject(for:))
    }

    /// In Select mode a drag of a chosen row carries every chosen row.
    private func selectedSubjects() -> [MenuSubject] {
        guard isEditing else { return [] }
        return (tableView.indexPathsForSelectedRows ?? []).sorted().compactMap(dragSubject(at:))
    }

    // MARK: Drop

    func tableView(_: UITableView, canHandle session: UIDropSession) -> Bool {
        MenuHost.canHandleDrop(session.items)
    }

    func tableView(
        _ tableView: UITableView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath _: IndexPath?,
    ) -> UITableViewDropProposal {
        let target = dropTarget(under: session)
        // A row still over its own list shows no sign; only a playlist row
        // takes a drag from its own list.
        if tableView.hasActiveDrag, target.playlistID == nil {
            return UITableViewDropProposal(operation: .cancel)
        }
        return menus.tableDropProposal(session.items, onto: target)
    }

    func tableView(_: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        menus.performDrop(coordinator.session.items, onto: dropTarget(under: coordinator.session))
    }

    /// What the finger is over: a row, or the list around the rows.
    private func dropTarget(under session: UIDropSession) -> MenuDropTarget {
        let item = tableView.indexPathForRow(at: session.location(in: tableView))
            .flatMap(dataSource.itemIdentifier(for:))
        return dropTarget(for: item)
    }

    // MARK: Spring loading

    func tableView(
        _: UITableView,
        shouldSpringLoadRowAt indexPath: IndexPath,
        with _: any UISpringLoadedInteractionContext,
    ) -> Bool {
        guard !isEditing, let item = dataSource.itemIdentifier(for: indexPath) else { return false }
        return springLoadsRow(item)
    }
}
