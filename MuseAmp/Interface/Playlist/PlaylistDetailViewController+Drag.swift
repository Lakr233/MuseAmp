//
//  PlaylistDetailViewController+Drag.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

// The playlist page drags its songs and takes drops between them: its own
// rows move there without Reorder mode, songs, albums, artists, playlists
// and audio files from elsewhere go in there (plan §7.2). The host does
// both; the page says which row and which gap.

extension PlaylistDetailViewController: UITableViewDragDelegate, UITableViewDropDelegate {
    func configureDragAndDrop() {
        tableView.dragInteractionEnabled = true
        tableView.dragDelegate = self
        tableView.dropDelegate = self
    }

    // MARK: Drag

    func tableView(_: UITableView, itemsForBeginning _: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let song = song(at: indexPath) else { return [] }
        return menus.dragItems(for: .song(song), selection: selectedSongSubjects())
    }

    func tableView(
        _: UITableView,
        itemsForAddingTo session: UIDragSession,
        at indexPath: IndexPath,
        point _: CGPoint,
    ) -> [UIDragItem] {
        guard let song = song(at: indexPath) else { return [] }
        return menus.dragItems(for: .song(song), adding: session)
    }

    func tableView(_ tableView: UITableView, dragPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        tableView.cellForRow(at: indexPath).map { MenuPreview.dragParameters(for: $0) }
    }

    /// Rows chosen in Reorder mode: a drag of one carries them all.
    private func selectedSongSubjects() -> [MenuSubject] {
        guard tableView.isEditing else { return [] }
        return (tableView.indexPathsForSelectedRows ?? []).sorted().compactMap { song(at: $0).map(MenuSubject.song) }
    }

    // MARK: Drop

    func tableView(_: UITableView, canHandle session: UIDropSession) -> Bool {
        MenuHost.canHandleDrop(session.items)
    }

    func tableView(
        _ tableView: UITableView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?,
    ) -> UITableViewDropProposal {
        menus.tableDropProposal(
            session.items,
            onto: dropTarget(at: destinationIndexPath),
            isReorder: tableView.hasActiveDrag,
        )
    }

    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        menus.performDrop(
            coordinator.session.items,
            onto: dropTarget(at: coordinator.destinationIndexPath),
            isReorder: tableView.hasActiveDrag,
        )
    }

    func tableView(_ tableView: UITableView, dropPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        tableView.cellForRow(at: indexPath).map { MenuPreview.dragParameters(for: $0) }
    }

    /// The gap a drop lands in: above the songs is the first, below them
    /// the last.
    private func dropTarget(at indexPath: IndexPath?) -> MenuDropTarget {
        let snapshot = dataSource.snapshot()
        let songCount = snapshot.indexOfSection(.tracks).map { _ in snapshot.numberOfItems(inSection: .tracks) } ?? 0
        let section = indexPath.flatMap { snapshot.sectionIdentifiers.indices.contains($0.section) ? snapshot.sectionIdentifiers[$0.section] : nil }
        let row: Int? = switch section {
        case .header: nil
        case .tracks: indexPath?.row
        case .footer, .none: songCount
        }
        return .playlistPage(playlistID, index: MenuDragDrop.insertionIndex(row: row, songCount: songCount))
    }
}
