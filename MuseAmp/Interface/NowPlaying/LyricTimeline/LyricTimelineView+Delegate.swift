import Combine
import UIKit

extension LyricTimelineView: UITableViewDelegate {
    // MARK: - Row Height

    func tableView(_: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard items.indices.contains(indexPath.row),
              case .message = items[indexPath.row]
        else {
            return UITableView.automaticDimension
        }
        let spacerTotal = items.reduce(CGFloat(0)) { sum, item in
            if case let .spacer(height) = item {
                return sum + height
            }
            return sum
        }
        return max(44, tableView.bounds.height - spacerTotal)
    }

    // MARK: - Selection

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard items.indices.contains(indexPath.row),
              Self.seekTime(for: items[indexPath.row], in: renderedTimeline) != nil
        else {
            AppLog.verbose(self, "didSelectRow ignored row without a seek target row=\(indexPath.row)")
            return
        }
        AppLog.info(self, "didSelectRow seeking row=\(indexPath.row)")
        seekToLine(at: indexPath.row)
        interactionSubject.send()
        scrollToRow(indexPath.row)
    }

    // MARK: - Context Menu

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        // Resolve the pressed line now: the menu is built later, by which
        // time a track change or reload may have replaced `items`.
        guard let menuContext = makeLineMenuContext(at: indexPath.row) else {
            return nil
        }
        interactionSubject.send()
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.lineMenuProvider.menu(context: menuContext)
        }
    }

    func tableView(
        _: UITableView,
        willDisplayContextMenu _: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        isLineMenuVisible = true
    }

    func tableView(
        _: UITableView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        isLineMenuVisible = false
        interactionSubject.send()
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

    // MARK: - Scroll Delegate

    func scrollViewWillBeginDragging(_: UIScrollView) {
        interactionSubject.send()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating else { return }
        interactionSubject.send()
    }

    /// Restart the cooldown from the moment the user lets go, so the list
    /// returns to the active line about a second after the scroll ends.
    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate _: Bool) {
        interactionSubject.send()
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) {
        interactionSubject.send()
    }

    // MARK: - Programmatic Scroll

    func focusCurrentLine() {
        guard !isProgrammaticScrollSuppressed, !isLineMenuVisible else {
            AppLog.verbose(self, "focusCurrentLine skipped, programmatic scroll suppressed")
            return
        }

        guard let activeRow = items.firstIndex(where: {
            if case let .line(_, _, isActive) = $0 {
                return isActive
            }
            return false
        }) else {
            // Timed lyrics with no active line means playback sits before the
            // first timestamp (e.g. right after a track change). Reset to the
            // top instead of staying wherever the previous song left the list.
            let hasTimedLines = items.contains {
                if case .line = $0 {
                    return true
                }
                return false
            }
            if hasTimedLines {
                AppLog.verbose(self, "focusCurrentLine no active line, resetting to top")
                scrollToTop()
            } else {
                AppLog.verbose(self, "focusCurrentLine no active line")
            }
            return
        }

        AppLog.verbose(self, "focusCurrentLine activeRow=\(activeRow)")
        scrollToRow(activeRow)
    }

    func scrollToTop() {
        guard tableView.contentOffset.y > 5 else { return }
        animateScroll(to: 0)
    }

    func scrollToRow(_ row: Int) {
        layoutIfNeeded()

        let cellRect = tableView.rectForRow(at: IndexPath(row: row, section: 0))
        let targetY = cellRect.midY - tableView.bounds.height * Layout.activeLineAnchorFraction
        let maxY = tableView.contentSize.height - tableView.bounds.height
        let clampedY = min(max(targetY, 0), max(maxY, 0))

        guard abs(tableView.contentOffset.y - clampedY) > 5 else {
            AppLog.verbose(self, "scrollToRow row=\(row) skipped, already in position")
            return
        }
        AppLog.verbose(self, "scrollToRow row=\(row) target=\(Int(clampedY)) current=\(Int(tableView.contentOffset.y))")
        animateScroll(to: clampedY)
    }

    private func animateScroll(to targetY: CGFloat) {
        Interface.smoothSpringAnimate {
            self.tableView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
            self.layoutIfNeeded()
        }
    }

    private func contextMenuPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        CellContextMenuPreviewHelper.targetedPreview(
            for: configuration,
            in: tableView,
            backgroundColor: .clear,
        )
    }
}
