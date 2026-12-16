import LNPopupController
import UIKit

/// Hosts the relaxed and Catalyst popup bar. LNPopupController keeps the bar
/// frame at the full container width, so the open popup covers the whole
/// window; the bar's margins place the floating bar in the secondary column,
/// three fifths of its width and centred, or on one side of the fold of a
/// partly opened iPhone Duo.
final class PopupBarSplitViewController: UISplitViewController {
    private enum SidebarLayout {
        case live
        case pinned(sidebarVisible: Bool)
    }

    /// Pinned from `willShow` / `willHide` until the bar animation ends,
    /// because `displayMode` still describes the old state while the
    /// transition lays out.
    private var sidebarLayout: SidebarLayout = .live
    private var sidebarLayoutGeneration = 0
    /// The fold the popup bar was last laid out around.
    private var popupBarFold: CGRect?

    var isSidebarVisible: Bool {
        displayMode == .oneBesideSecondary || displayMode == .oneOverSecondary
    }

    /// LNPopupController closes an open popup on Escape with its own
    /// animation, from a press handler that runs before any key command.
    /// The relaxed Now Playing closes with its slide instead.
    private var escapeClosableNowPlaying: NowPlayingRelaxedController? {
        guard popupPresentationState == .open else { return nil }
        return popupContent as? NowPlayingRelaxedController
    }

    private static func containsEscape(_ presses: Set<UIPress>) -> Bool {
        presses.contains { $0.key?.keyCode == .keyboardEscape }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard Self.containsEscape(presses), escapeClosableNowPlaying != nil else {
            super.pressesBegan(presses, with: event)
            return
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard Self.containsEscape(presses), let nowPlaying = escapeClosableNowPlaying else {
            super.pressesEnded(presses, with: event)
            return
        }
        nowPlaying.closeBySlidingDown()
    }

    /// Skips the column layout while the split view is out of the window.
    /// A fold or a compact resize detaches it in the middle of the window's
    /// size transition, after UIKit has planned a column layout for the new
    /// size. Blocks queued alongside that transition, LNPopupController's
    /// display-mode handler among them, then force a layout of the detached
    /// view, which still has the old size, and UIKit raises "unexpected
    /// column dimension for resizing". The view is laid out again when it is
    /// back in a window.
    override func viewWillLayoutSubviews() {
        guard view.window != nil else { return }
        super.viewWillLayoutSubviews()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        _ = Self.isPopupBarMarginsHookAvailable
        // The margins override already keeps the bar out of the sidebar; this
        // also keeps the sidebar's children from reserving room for the bar.
        popupBarAvoidsPrimaryColumn = true
        view.observeHinge { [weak self] in
            self?.animatePopupBarAroundFoldIfNeeded()
        }
    }

    private func layoutPopupBar() {
        view.setNeedsLayout()
        view.layoutIfNeeded()
        popupBar.layoutIfNeeded()
    }

    /// The hinge reports every angle; the bar moves only when the fold
    /// appears, goes away or lands somewhere else.
    private func animatePopupBarAroundFoldIfNeeded() {
        let fold = view.activeVerticalFold()
        guard fold != popupBarFold, popupPresentationState != .barHidden else { return }
        AppLog.info(self, "popup bar fold changed fold=\(fold.map { "\($0)" } ?? "nil")")
        Interface.springAnimate { [weak self] in
            self?.layoutPopupBar()
        }
    }

    /// Moves the popup bar toward its layout for the sidebar's upcoming
    /// visibility, alongside the column transition when there is one.
    func animatePopupBarToCurrentLayout(sidebarWillBeVisible: Bool) {
        guard popupPresentationState != .barHidden else { return }
        sidebarLayout = .pinned(sidebarVisible: sidebarWillBeVisible)
        sidebarLayoutGeneration += 1
        let generation = sidebarLayoutGeneration

        let relayout: () -> Void = { [weak self] in
            self?.layoutPopupBar()
        }
        // A cancelled interactive transition leaves the sidebar where it was,
        // so the bar animates back to the live layout.
        let finish: (_ cancelled: Bool) -> Void = { [weak self] cancelled in
            guard let self, sidebarLayoutGeneration == generation else { return }
            sidebarLayout = .live
            guard cancelled else {
                view.setNeedsLayout()
                return
            }
            Interface.springAnimate(animations: relayout)
        }

        let animatesAlongside = transitionCoordinator?.animate(
            alongsideTransition: { _ in relayout() },
            completion: { context in finish(context.isCancelled) },
        ) ?? false
        guard !animatesAlongside else { return }
        DispatchQueue.main.async {
            Interface.springAnimate(animations: relayout) { _ in finish(false) }
        }
    }

    /// Margins that leave three fifths of the secondary column for the bar,
    /// centred in that column. A bar that would cross `fold`, measured from
    /// the leading edge, takes the wider side of it instead.
    ///
    /// LNPopupController insets the visible bar from these margins by the
    /// safe area and its own gap. The safe area belongs to the window's
    /// edges, so a margin that ends at the fold leaves it out.
    static func popupBarMargins(
        containerWidth: CGFloat,
        sidebarWidth: CGFloat,
        primaryEdge: UISplitViewController.PrimaryEdge,
        fold: ClosedRange<CGFloat>? = nil,
        safeAreaInsets: NSDirectionalEdgeInsets = .zero,
    ) -> NSDirectionalEdgeInsets {
        guard containerWidth > 0 else { return .zero }
        let sideGap = (containerWidth - sidebarWidth) / 5
        let leadingSidebar = primaryEdge == .leading ? sidebarWidth : 0
        let trailingSidebar = sidebarWidth - leadingSidebar
        let centred = NSDirectionalEdgeInsets(
            top: 0,
            leading: leadingSidebar + sideGap,
            bottom: 0,
            trailing: trailingSidebar + sideGap,
        )
        guard let fold,
              fold.upperBound > centred.leading,
              fold.lowerBound < containerWidth - centred.trailing
        else {
            return centred
        }

        let widthBeforeFold = fold.lowerBound - max(leadingSidebar, safeAreaInsets.leading)
        let widthAfterFold = containerWidth - max(trailingSidebar, safeAreaInsets.trailing) - fold.upperBound
        guard widthBeforeFold > widthAfterFold else {
            return NSDirectionalEdgeInsets(
                top: 0,
                leading: fold.upperBound - safeAreaInsets.leading,
                bottom: 0,
                trailing: trailingSidebar,
            )
        }
        return NSDirectionalEdgeInsets(
            top: 0,
            leading: leadingSidebar,
            bottom: 0,
            trailing: containerWidth - fold.lowerBound - safeAreaInsets.trailing,
        )
    }

    private var isSidebarVisibleForPopupBar: Bool {
        switch sidebarLayout {
        case let .pinned(sidebarVisible): sidebarVisible
        case .live: isSidebarVisible
        }
    }
}

// MARK: - LNPopupController Margins Hook

extension PopupBarSplitViewController {
    /// Private LNPopupController selector that `UISplitViewController`
    /// implements and calls on every popup bar layout pass.
    static let popupBarMarginsSelector = NSSelectorFromString("_ln_popupBarMarginsForPopupBar:")
    /// Private `LNPopupBar` property that stores and applies those margins.
    static let popupBarAppliedMarginsSelector = NSSelectorFromString("_hackyMarginsInSuperviewSemanticContext")

    /// Checked once; when LNPopupController renames the hook, the bar falls
    /// back to its own sidebar-avoiding layout and this logs why.
    static let isPopupBarMarginsHookAvailable: Bool = {
        let hasMarginsHook = UISplitViewController.instancesRespond(to: popupBarMarginsSelector)
        let hasAppliedMargins = LNPopupBar.instancesRespond(to: popupBarAppliedMarginsSelector)
        guard hasMarginsHook, hasAppliedMargins else {
            AppLog.error(
                "PopupBarSplitViewController+Layout",
                "LNPopupController popup bar margins hook missing marginsHook=\(hasMarginsHook) appliedMargins=\(hasAppliedMargins); the split view popup bar falls back to the LNPopupController layout",
            )
            return false
        }
        return true
    }()

    /// Overrides `-[UISplitViewController _ln_popupBarMarginsForPopupBar:]`
    /// for this class only, replacing LNPopupController's sidebar inset.
    @objc(_ln_popupBarMarginsForPopupBar:)
    func popupBarMargins(for _: LNPopupBar) -> NSDirectionalEdgeInsets {
        let fold = view.activeVerticalFold()
        popupBarFold = fold
        let width = view.bounds.width
        let safeArea = view.safeAreaInsets
        let isRightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        return Self.popupBarMargins(
            containerWidth: width,
            sidebarWidth: isSidebarVisibleForPopupBar ? primaryColumnWidth : 0,
            primaryEdge: primaryEdge,
            fold: fold.map { isRightToLeft ? (width - $0.maxX) ... (width - $0.minX) : $0.minX ... $0.maxX },
            safeAreaInsets: NSDirectionalEdgeInsets(
                top: 0,
                leading: isRightToLeft ? safeArea.right : safeArea.left,
                bottom: 0,
                trailing: isRightToLeft ? safeArea.left : safeArea.right,
            ),
        )
    }
}
