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

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let item = displayItem(at: indexPath),
              let currentPlayerIndex = playerIndex
        else {
            return nil
        }

        let queueIndex = item.queueIndex
        let isCurrentTrack = queueIndex == currentPlayerIndex
        let isHistoryTrack = queueIndex < currentPlayerIndex

        return UIContextMenuConfiguration(
            identifier: indexPath as NSIndexPath,
            previewProvider: nil,
        ) { [weak self] _ in
            let primaryAction = if isCurrentTrack {
                UIAction(
                    title: String(localized: "Play from Beginning"),
                    image: UIImage(systemName: "arrow.counterclockwise"),
                ) { _ in
                    self?.onRestartCurrentTrack()
                }
            } else {
                UIAction(
                    title: String(localized: "Play from Here"),
                    image: UIImage(systemName: "play"),
                ) { _ in
                    self?.onPlayFromHere(queueIndex)
                }
            }

            let secondaryAction = if isHistoryTrack {
                UIAction(
                    title: String(localized: "Play Next"),
                    image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward"),
                ) { _ in
                    self?.onPlayNext(queueIndex)
                }
            } else {
                UIAction(
                    title: String(localized: "Remove from Queue"),
                    image: UIImage(systemName: "text.badge.minus"),
                    attributes: .destructive,
                ) { _ in
                    self?.pendingContextMenuRemoval = queueIndex
                }
            }

            let navigation = self?.navigationActions(queueIndex) ?? []
            guard !navigation.isEmpty else {
                return UIMenu(children: [primaryAction, secondaryAction])
            }
            return UIMenu(children: [
                UIMenu(options: .displayInline, children: [primaryAction, secondaryAction]),
                UIMenu(options: .displayInline, children: navigation),
            ])
        }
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
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?,
    ) {
        guard let queueIndex = pendingContextMenuRemoval else { return }
        pendingContextMenuRemoval = nil

        if let animator {
            animator.addCompletion { [weak self] in
                self?.onRemoveQueueTrack(queueIndex)
            }
        } else {
            onRemoveQueueTrack(queueIndex)
        }
    }

    private func contextMenuPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        CellContextMenuPreviewHelper.targetedPreview(
            for: configuration,
            in: queueTableView,
            backgroundColor: Palette.rowHighlightColor,
        )
    }
}
