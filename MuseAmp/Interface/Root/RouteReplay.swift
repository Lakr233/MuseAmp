//
//  RouteReplay.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

/// Reads a navigation stack as values and rebuilds a stack from them, for
/// a fold or a size-class change. Each root keeps its own controllers; the
/// incoming one gets new pages built from the outgoing one's values.
@MainActor
enum RouteReplay {
    enum ScrollRestoration {
        /// Restore every page, loading the views of new pages so they can
        /// be scrolled once they appear. For the section on screen.
        case allPages
        /// Restore only pages whose views are already loaded. For hidden
        /// sections, so they start no loading of their own.
        case loadedPagesOnly
    }

    /// The stack's pages above its first controller, up to the first page
    /// without a route, and how far each was scrolled.
    static func capture(_ navigationController: UINavigationController) -> SectionNavigationState {
        let controllers = navigationController.viewControllers
        guard let root = controllers.first else { return SectionNavigationState() }
        var pages: [RoutedPage] = []
        for page in controllers.dropFirst() {
            guard let route = LibraryRoutePages.route(of: page) else { break }
            pages.append(RoutedPage(route: route, scroll: ScrollPositionKeeper.capture(in: page)))
        }
        return SectionNavigationState(
            rootScroll: ScrollPositionKeeper.capture(in: root),
            pages: pages,
        )
    }

    /// Makes the stack show `state` above its first controller without
    /// animation. Pages that already match keep their controllers; the
    /// rest are built from their routes.
    static func replay(
        _ state: SectionNavigationState,
        on navigationController: UINavigationController,
        environment: AppEnvironment,
        scrollRestoration: ScrollRestoration,
    ) {
        let controllers = navigationController.viewControllers
        guard let root = controllers.first else { return }
        var stack = [root]
        var keepsExisting = true
        for (index, page) in state.pages.enumerated() {
            let existingIndex = index + 1
            if keepsExisting,
               existingIndex < controllers.count,
               LibraryRoutePages.route(of: controllers[existingIndex]) == page.route
            {
                stack.append(controllers[existingIndex])
                continue
            }
            keepsExisting = false
            stack.append(LibraryRoutePages.makePage(for: page.route, environment: environment))
        }
        if stack.count != controllers.count || zip(stack, controllers).contains(where: { $0 !== $1 }) {
            navigationController.setViewControllers(stack, animated: false)
        }

        let positions = [state.rootScroll] + state.pages.map(\.scroll)
        for (controller, position) in zip(stack, positions) {
            guard let position else { continue }
            switch scrollRestoration {
            case .allPages:
                controller.loadViewIfNeeded()
            case .loadedPagesOnly:
                guard controller.isViewLoaded else { continue }
            }
            ScrollPositionKeeper.restore(position, in: controller)
        }
    }
}

/// A page whose rows arrive after its first layout, such as an album page
/// reading the library. Its scroll position is restored only once it is
/// ready: before that, a position below the header would be clamped to the
/// short content and lost.
@MainActor
protocol ScrollRestoreReadiness: AnyObject {
    var isReadyForScrollRestore: Bool { get }
}

/// Reads how far a page is scrolled, and scrolls a page back there once it
/// is on screen and its rows are loaded.
@MainActor
enum ScrollPositionKeeper {
    static func capture(in viewController: UIViewController) -> ScrollPosition? {
        // A page not shown since the last swap still waits for its
        // position; its offset has not moved there yet.
        if let pending = viewController.viewIfLoaded?.subviews.lazy.compactMap({ $0 as? ScrollRestoreProbe }).first {
            return pending.position
        }
        guard let scrollView = viewController.primaryScrollView else { return nil }
        let visibleTop = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        // At the top stays at the top, whatever the header's height becomes
        // at the new width.
        guard visibleTop > 0.5 else { return .distanceFromTop(0) }
        if let tableView = scrollView as? UITableView {
            let rows = (tableView.indexPathsForVisibleRows ?? []).sorted()
            for indexPath in rows {
                let rect = tableView.rectForRow(at: indexPath)
                if rect.maxY > visibleTop + 0.5 {
                    return .row(indexPath, scrolledPast: visibleTop - rect.minY)
                }
            }
        }
        return .distanceFromTop(max(visibleTop, 0))
    }

    static func restore(_ position: ScrollPosition, in viewController: UIViewController) {
        guard let view = viewController.viewIfLoaded else { return }
        for case let earlier as ScrollRestoreProbe in view.subviews {
            earlier.finish()
        }
        let probe = ScrollRestoreProbe(position: position, owner: viewController)
        view.addSubview(probe)
        if view.window != nil {
            probe.start()
        }
    }

    /// The content offset that shows `position`, or nil while the rows or
    /// the content it needs are not there yet.
    static func targetOffset(for position: ScrollPosition, in scrollView: UIScrollView) -> CGPoint? {
        let inset = scrollView.adjustedContentInset
        let minY = -inset.top
        if case let .distanceFromTop(distance) = position, distance < 1 {
            return CGPoint(x: scrollView.contentOffset.x, y: minY)
        }
        // Not laid out yet.
        guard scrollView.bounds.height > 0, scrollView.contentSize.height > 0 else { return nil }
        let maxY = max(minY, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        let desired: CGFloat
        switch position {
        case let .row(indexPath, scrolledPast):
            guard let tableView = scrollView as? UITableView,
                  indexPath.section < tableView.numberOfSections,
                  indexPath.row < tableView.numberOfRows(inSection: indexPath.section)
            else {
                return nil
            }
            desired = tableView.rectForRow(at: indexPath).minY + scrolledPast - inset.top
        case let .distanceFromTop(distance):
            desired = distance - inset.top
            // Wait for content tall enough to scroll that far.
            guard desired <= maxY + 0.5 else { return nil }
        }
        return CGPoint(x: scrollView.contentOffset.x, y: min(max(desired, minY), maxY))
    }
}

/// Rides inside a page's view and restores its scroll position when the
/// view enters a window: right after the first layout, then once more after
/// the navigation bar has settled. Gives up when the user scrolls first, or
/// when the rows do not arrive within a few seconds of the page being ready.
/// Time spent waiting for the page itself to load (a slow server, a busy
/// device) does not count against those few seconds, up to a longer limit.
final class ScrollRestoreProbe: UIView {
    private static let retryInterval: TimeInterval = 0.1
    private static let patience: TimeInterval = 3
    private static let loadingPatience: TimeInterval = 30

    let position: ScrollPosition
    private weak var owner: UIViewController?
    private var deadline = Date.distantFuture
    private var loadingDeadline = Date.distantFuture
    private var appliedCount = 0
    private var isAttemptScheduled = false

    init(position: ScrollPosition, owner: UIViewController) {
        self.position = position
        self.owner = owner
        super.init(frame: .zero)
        isHidden = true
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        start()
    }

    /// Starts trying, with fresh patience, now that the page is showing.
    func start() {
        deadline = Date(timeIntervalSinceNow: Self.patience)
        loadingDeadline = Date(timeIntervalSinceNow: Self.loadingPatience)
        scheduleAttempt()
    }

    private func scheduleAttempt(after delay: TimeInterval = 0) {
        guard !isAttemptScheduled else { return }
        isAttemptScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.isAttemptScheduled = false
            self?.attempt()
        }
    }

    private func attempt() {
        guard superview != nil, window != nil else { return }
        guard deadline.timeIntervalSinceNow > 0, let owner else {
            finish()
            return
        }
        // Not laid out yet.
        guard let scrollView = owner.primaryScrollView else {
            scheduleAttempt(after: Self.retryInterval)
            return
        }
        if scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating {
            finish()
            return
        }
        // The page is still loading: wait without using up the patience.
        guard (owner as? ScrollRestoreReadiness)?.isReadyForScrollRestore ?? true else {
            if loadingDeadline.timeIntervalSinceNow > 0 {
                deadline = Date(timeIntervalSinceNow: Self.patience)
            }
            scheduleAttempt(after: Self.retryInterval)
            return
        }
        // The rows the position needs are not there yet.
        guard let target = ScrollPositionKeeper.targetOffset(for: position, in: scrollView) else {
            scheduleAttempt(after: Self.retryInterval)
            return
        }
        scrollView.setContentOffset(target, animated: false)
        appliedCount += 1
        guard appliedCount < 2 else {
            finish()
            return
        }
        scheduleAttempt(after: Self.retryInterval)
    }

    func finish() {
        removeFromSuperview()
    }
}
