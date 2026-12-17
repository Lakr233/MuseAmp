//
//  SearchViewController+Drag.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

// Search results drag as what their menus are about: songs (a lyric row as
// its song), albums, artists and playlists (plan §7.1). Search takes no
// drops itself; files dropped on it reach the app window.

extension SearchViewController: UITableViewDragDelegate {
    func configureDragging() {
        resultsTableView.dragInteractionEnabled = true
        resultsTableView.dragDelegate = self
    }

    func tableView(_ tableView: UITableView, itemsForBeginning _: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let subject = dragSubject(in: tableView, at: indexPath) else { return [] }
        return menus.dragItems(for: subject)
    }

    func tableView(
        _ tableView: UITableView,
        itemsForAddingTo session: UIDragSession,
        at indexPath: IndexPath,
        point _: CGPoint,
    ) -> [UIDragItem] {
        guard let subject = dragSubject(in: tableView, at: indexPath) else { return [] }
        return menus.dragItems(for: subject, adding: session)
    }

    func tableView(_ tableView: UITableView, dragPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard dragSubject(in: tableView, at: indexPath) != nil else { return nil }
        return tableView.cellForRow(at: indexPath).map { MenuPreview.dragParameters(for: $0) }
    }

    private func dragSubject(in tableView: UITableView, at indexPath: IndexPath) -> MenuSubject? {
        guard tableView === resultsTableView,
              case let .row(id) = resultsDataSource.itemIdentifier(for: indexPath),
              let row = rowsByID[id]
        else { return nil }
        return menuSubject(for: row)
    }
}
