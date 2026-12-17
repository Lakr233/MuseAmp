//
//  SidebarViewController+Drag.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

// Sidebar playlists drag out as playlists and take songs, albums, artists,
// playlists and audio files. Hovering a drag over a playlist, or over All
// Playlists, opens it (spring loading), so a drop can go between its
// songs (plan §7.2, §8.8). The host carries the drop out.

extension SidebarViewController: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func configureDragAndDrop() {
        collectionView.dragInteractionEnabled = true
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.isSpringLoaded = true
    }

    /// Rows that open while a drag hovers over them.
    static func springLoads(_ item: SidebarItem) -> Bool {
        switch item {
        case .playlist, .destination(.playlistList): true
        case .destination: false
        }
    }

    /// What a drop on the row lands on: a playlist, or the library, which
    /// imports files.
    static func dropTarget(for item: SidebarItem?) -> MenuDropTarget {
        guard case let .playlist(id) = item else {
            return .library
        }
        return .playlist(id)
    }

    // MARK: Drag

    func collectionView(_: UICollectionView, itemsForBeginning _: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let subject = dragSubject(at: indexPath) else { return [] }
        return menus.dragItems(for: subject)
    }

    func collectionView(
        _: UICollectionView,
        itemsForAddingTo session: UIDragSession,
        at indexPath: IndexPath,
        point _: CGPoint,
    ) -> [UIDragItem] {
        guard let subject = dragSubject(at: indexPath) else { return [] }
        return menus.dragItems(for: subject, adding: session)
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        collectionView.cellForItem(at: indexPath).map { MenuPreview.dragParameters(for: $0, cornerRadius: 10) }
    }

    private func dragSubject(at indexPath: IndexPath) -> MenuSubject? {
        guard case let .playlist(id) = dataSource.itemIdentifier(for: indexPath),
              environment.playlistStore.playlist(for: id) != nil
        else { return nil }
        return .playlist(id)
    }

    // MARK: Drop

    func collectionView(_: UICollectionView, canHandle session: UIDropSession) -> Bool {
        MenuHost.canHandleDrop(session.items)
    }

    func collectionView(
        _: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath _: IndexPath?,
    ) -> UICollectionViewDropProposal {
        let item = item(under: session)
        return menus.collectionDropProposal(
            session.items,
            onto: Self.dropTarget(for: item),
            springLoads: item.map(Self.springLoads) ?? false,
        )
    }

    func collectionView(_: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        menus.performDrop(coordinator.session.items, onto: dropTarget(under: coordinator.session))
    }

    private func dropTarget(under session: UIDropSession) -> MenuDropTarget {
        Self.dropTarget(for: item(under: session))
    }

    private func item(under session: UIDropSession) -> SidebarItem? {
        collectionView.indexPathForItem(at: session.location(in: collectionView))
            .flatMap(dataSource.itemIdentifier(for:))
    }

    // MARK: Spring loading

    func collectionView(
        _: UICollectionView,
        shouldSpringLoadItemAt indexPath: IndexPath,
        with _: any UISpringLoadedInteractionContext,
    ) -> Bool {
        dataSource.itemIdentifier(for: indexPath).map(Self.springLoads) ?? false
    }
}
