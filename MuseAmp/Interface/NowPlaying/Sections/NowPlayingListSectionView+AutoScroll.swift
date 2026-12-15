import UIKit

extension NowPlayingListSectionView {
    func performPendingAutoScrollIfNeeded(animated: Bool) {
        guard hasAppliedInitialSnapshot,
              pendingAutoScrollToQueueStart || needsInitialAutoScrollOnPresent
        else {
            return
        }

        guard bounds.width > 0,
              bounds.height > 0,
              queueTableView.bounds.height > 0,
              window != nil,
              !hasActiveProgrammaticScrollBlock()
        else {
            return
        }

        updateSpacerFramesIfNeeded()
        queueTableView.layoutIfNeeded()
        layoutIfNeeded()

        let targetOffsetY = targetQueueAnchorOffsetY()
        pendingAutoScrollToQueueStart = false
        needsInitialAutoScrollOnPresent = false
        AppLog.info(
            self,
            "queue refresh autoscroll targetOffsetY=\(String(format: "%.2f", targetOffsetY)) anchor=\(queueSnapshot.upcomingItems.isEmpty ? "controls-top" : "current-row@1/3") animated=\(animated) viewportHeight=\(String(format: "%.2f", queueTableView.bounds.height))",
        )

        let offset = CGPoint(x: 0, y: clampedOffsetY(targetOffsetY))
        if animated {
            Interface.smoothSpringAnimate {
                self.queueTableView.setContentOffset(offset, animated: false)
                self.layoutIfNeeded()
            }
        } else {
            queueTableView.setContentOffset(offset, animated: false)
        }
    }

    func targetQueueAnchorOffsetY() -> CGFloat {
        let adjustedTopInset = queueTableView.adjustedContentInset.top
        let historyHeight = CGFloat(queueSnapshot.historyItems.count) * Layout.queueRowHeight
        let controlsTopY = Layout.headerSpacerHeight + historyHeight

        if queueSnapshot.upcomingItems.isEmpty {
            return clampedOffsetY(controlsTopY - adjustedTopInset)
        }

        let currentRowMidY = controlsTopY + Layout.sectionHeaderHeight + (Layout.queueRowHeight / 2)
        let rawOffsetY = currentRowMidY
            - (queueTableView.bounds.height * Layout.activeRowAnchorFraction)
            - adjustedTopInset
        return clampedOffsetY(rawOffsetY)
    }

    func blockProgrammaticScroll() {
        programmaticScrollBlockDeadline = Date().addingTimeInterval(Layout.programmaticScrollBlockDuration)
        pendingProgrammaticScrollRetry?.cancel()

        let retryWorkItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pendingProgrammaticScrollRetry = nil
            guard programmaticScrollBlockDeadline.timeIntervalSinceNow <= 0 else { return }
            programmaticScrollBlockDeadline = .distantPast
            performPendingAutoScrollIfNeeded(animated: true)
        }

        pendingProgrammaticScrollRetry = retryWorkItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Layout.programmaticScrollBlockDuration,
            execute: retryWorkItem,
        )
    }

    func hasActiveProgrammaticScrollBlock() -> Bool {
        if programmaticScrollBlockDeadline.timeIntervalSinceNow <= 0 {
            programmaticScrollBlockDeadline = .distantPast
            return false
        }
        return true
    }

    func clampedOffsetY(_ offsetY: CGFloat) -> CGFloat {
        let maximumOffsetY = max(
            queueTableView.contentSize.height
                + queueTableView.adjustedContentInset.bottom
                - queueTableView.bounds.height,
            -queueTableView.adjustedContentInset.top,
        )
        return min(max(offsetY, -queueTableView.adjustedContentInset.top), maximumOffsetY)
    }
}
