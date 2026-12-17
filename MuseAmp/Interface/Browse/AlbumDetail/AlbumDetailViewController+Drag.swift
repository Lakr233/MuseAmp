//
//  AlbumDetailViewController+Drag.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

// The album page drags its songs: a downloaded one as its file, the rest as
// text. Nothing can be put on an album, so the page refuses songs and
// lists; files dropped on it are imported (plan §7).

extension AlbumDetailViewController: UITableViewDragDelegate, UITableViewDropDelegate {
    func configureDragAndDrop() {
        tableView.dragInteractionEnabled = true
        tableView.dragDelegate = self
        tableView.dropDelegate = self
    }

    // MARK: Drag

    func tableView(_: UITableView, itemsForBeginning _: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let song = songRef(at: indexPath) else { return [] }
        return menus.dragItems(for: .song(song))
    }

    func tableView(
        _: UITableView,
        itemsForAddingTo session: UIDragSession,
        at indexPath: IndexPath,
        point _: CGPoint,
    ) -> [UIDragItem] {
        guard let song = songRef(at: indexPath) else { return [] }
        return menus.dragItems(for: .song(song), adding: session)
    }

    func tableView(_ tableView: UITableView, dragPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        tableView.cellForRow(at: indexPath).map { MenuPreview.dragParameters(for: $0) }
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
        // A song still over its own page shows no sign.
        guard !tableView.hasActiveDrag else {
            return UITableViewDropProposal(operation: .cancel)
        }
        return menus.tableDropProposal(session.items, onto: .refusing)
    }

    func tableView(_: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        menus.performDrop(coordinator.session.items, onto: .refusing)
    }
}
