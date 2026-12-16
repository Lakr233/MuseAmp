//
//  CatalogPageViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

/// What the album and artist pages ask of their `CatalogPageModel`.
@MainActor
protocol CatalogPageControlling: AnyObject {
    func refresh()
    func setVisible(_ visible: Bool)
    func appDidBecomeActive()
    func libraryDidChange(_ change: LibraryChange?)
    func beginHolding(_ reason: CatalogPageTypes.HoldReason)
    func endHolding(_ reason: CatalogPageTypes.HoldReason)
}

extension CatalogPageModel: CatalogPageControlling {}

/// What the album and artist pages share: visibility, library and app
/// notifications, pull to refresh, and holding updates while the page is
/// touched (UI 8, rule 3).
@MainActor
class CatalogPageViewController: MediaDetailViewController, UITableViewDelegate {
    private let pageModel: any CatalogPageControlling
    /// VoiceOver focus inside one of these cells holds updates, so the
    /// focused element does not move under the listener.
    private let heldCellTypes: [UIView.Type]

    lazy var pullToRefresh: UIRefreshControl = {
        let control = UIRefreshControl()
        control.addAction(UIAction { [weak self] _ in self?.pageModel.refresh() }, for: .valueChanged)
        return control
    }()

    init(pageModel: any CatalogPageControlling, heldCellTypes: [UIView.Type], tableStyle: UITableView.Style) {
        self.pageModel = pageModel
        self.heldCellTypes = heldCellTypes
        super.init(tableStyle: tableStyle)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleLibraryDidSync(_:)), name: .libraryDidSync, object: nil)
        center.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil,
        )
        center.addObserver(
            self,
            selector: #selector(handleAccessibilityFocus(_:)),
            name: UIAccessibility.elementFocusedNotification,
            object: nil,
        )
    }

    @MainActor deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pageModel.setVisible(true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        pageModel.setVisible(false)
    }

    /// Runs after the model has heard of a library change.
    func libraryDidSync() {}

    @objc private func handleLibraryDidSync(_ notification: Notification) {
        pageModel.libraryDidChange(notification.userInfo?[AppNotificationUserInfoKey.libraryChange] as? LibraryChange)
        libraryDidSync()
    }

    @objc private func handleDidBecomeActive() {
        pageModel.appDidBecomeActive()
    }

    @objc private func handleAccessibilityFocus(_ notification: Notification) {
        var current = notification.userInfo?[UIAccessibility.focusedElementUserInfoKey] as? UIView
        while let candidate = current, candidate !== tableView {
            if heldCellTypes.contains(where: { candidate.isKind(of: $0) }) {
                pageModel.beginHolding(.accessibilityFocus)
                return
            }
            current = candidate.superview
        }
        pageModel.endHolding(.accessibilityFocus)
    }

    /// Pull to refresh exists while a server could know the page (UI 8,
    /// rule 8).
    func updatePullToRefresh(canRefresh: Bool) {
        if canRefresh, tableView.refreshControl == nil {
            tableView.refreshControl = pullToRefresh
        } else if !canRefresh, tableView.refreshControl != nil, !pullToRefresh.isRefreshing {
            tableView.refreshControl = nil
        }
    }

    // MARK: Holding updates while the page is touched

    func tableView(
        _: UITableView,
        willDisplayContextMenu _: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        pageModel.beginHolding(.contextMenu)
    }

    func tableView(
        _: UITableView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?,
    ) {
        guard let animator else {
            pageModel.endHolding(.contextMenu)
            return
        }
        animator.addCompletion { [weak self] in
            self?.pageModel.endHolding(.contextMenu)
        }
    }

    func scrollViewWillBeginDragging(_: UIScrollView) {
        pageModel.beginHolding(.scrolling)
    }

    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            pageModel.endHolding(.scrolling)
        }
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) {
        pageModel.endHolding(.scrolling)
    }

    func scrollViewDidEndScrollingAnimation(_: UIScrollView) {
        pageModel.endHolding(.scrolling)
    }
}
