import UIKit

extension NowPlayingListSectionView {
    func tableView(_: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        if case .track = dataSource.itemIdentifier(for: indexPath) {
            return true
        }
        return false
    }

    func tableView(_: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        switch dataSource.itemIdentifier(for: indexPath) {
        case .controls:
            Layout.sectionHeaderHeight
        case .emptyQueue:
            72
        case .footer:
            Layout.footerRowHeight
        case .track, nil:
            queueTableView.rowHeight
        }
    }

    func tableView(_: UITableView, heightForHeaderInSection _: Int) -> CGFloat {
        .leastNonzeroMagnitude
    }

    func tableView(_: UITableView, viewForHeaderInSection _: Int) -> UIView? {
        nil
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard let item = displayItem(at: indexPath) else { return }
        onSelectQueueTrack(item.queueIndex)
    }

    /// The row's menu, named by its row: one song can be queued twice.
    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let menus, let (subject, rowKey) = menuSubject(at: indexPath) else {
            return nil
        }
        return menus.contextMenu(subject, rowKey: rowKey)
    }

    func tableView(
        _: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        contextMenuPreview(for: configuration)
    }

    func tableView(
        _: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        contextMenuPreview(for: configuration)
    }

    func tableView(
        _: UITableView,
        willDisplayContextMenu configuration: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        menus?.contextMenuWillDisplay(configuration)
    }

    /// Remove from Queue waits until the menu has gone, so its row does not
    /// leave under it.
    func tableView(
        _: UITableView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?,
    ) {
        menus?.contextMenuWillEnd(animator: animator)
    }

    /// Remove, without asking, on the songs still to come (plan §8.5).
    func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard let menus,
              let item = displayItem(at: indexPath),
              let playerIndex, item.queueIndex > playerIndex,
              let (subject, _) = menuSubject(at: indexPath)
        else {
            return nil
        }
        return menus.trailingSwipe(subject)
    }

    /// The row's menu as VoiceOver actions.
    func applyMenuAccessibilityActions(to cell: UITableViewCell, at indexPath: IndexPath) {
        guard let menus, let (subject, _) = menuSubject(at: indexPath) else { return }
        menus.applyAccessibilityActions(to: cell, for: subject)
    }

    /// The queue row as a menu subject, with the song the queue holds at
    /// its index, and the row's key.
    private func menuSubject(at indexPath: IndexPath) -> (MenuSubject, String)? {
        guard case let .track(trackID, occurrence) = dataSource.itemIdentifier(for: indexPath),
              let item = displayItem(at: indexPath)
        else {
            return nil
        }
        let queue = menus?.environment.playbackController.latestSnapshot.queue ?? []
        guard queue.indices.contains(item.queueIndex), queue[item.queueIndex].id == trackID else {
            return nil
        }
        let song = SongRef(queue[item.queueIndex])
        return (.queueItem(index: item.queueIndex, song: song), Self.rowKey(trackID: trackID, occurrence: occurrence))
    }

    private static func rowKey(trackID: String, occurrence: Int) -> String {
        "\(occurrence):\(trackID)"
    }

    private func contextMenuPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        MenuPreview.targetedPreview(
            for: configuration,
            in: queueTableView,
            backgroundColor: Palette.rowHighlightColor,
        ) { [weak self] itemID in
            guard let key = itemID.rowKey,
                  let separator = key.firstIndex(of: ":"),
                  let occurrence = Int(key[..<separator])
            else {
                return nil
            }
            let trackID = String(key[key.index(after: separator)...])
            return self?.dataSource.indexPath(for: .track(trackID: trackID, occurrence: occurrence))
        }
    }
}
