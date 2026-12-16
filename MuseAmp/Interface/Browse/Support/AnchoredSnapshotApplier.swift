//
//  AnchoredSnapshotApplier.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

/// Applies a diffable snapshot without moving what the user is looking at
/// (UI 8, rules 2 to 4):
///
/// - An equal snapshot with nothing to reconfigure applies nothing.
/// - Otherwise it remembers the first fully visible row and its distance
///   from the top, applies without animation, and puts that row back at the
///   same distance. Rows inserted or removed above it do not move it.
/// - While `topItem` (the page header) is visible, the header is the anchor:
///   the content offset is left as it is.
@MainActor
enum AnchoredSnapshotApplier {
    private struct Anchor<Item: Hashable & Sendable> {
        let item: Item
        /// Row top minus content offset, before the change.
        let distance: CGFloat
    }

    /// Returns false when nothing was applied.
    @discardableResult
    static func apply<Section: Hashable & Sendable, Item: Hashable & Sendable>(
        _ snapshot: NSDiffableDataSourceSnapshot<Section, Item>,
        to dataSource: UITableViewDiffableDataSource<Section, Item>,
        in tableView: UITableView,
        topItem: Item? = nil,
    ) -> Bool {
        let current = dataSource.snapshot()
        if snapshot.reconfiguredItemIdentifiers.isEmpty, hasSameLayout(current, snapshot) {
            return false
        }
        let anchor = captureAnchor(in: tableView, dataSource: dataSource, topItem: topItem)
        dataSource.apply(snapshot, animatingDifferences: false)
        if let anchor {
            restore(anchor, in: tableView, dataSource: dataSource)
        }
        return true
    }

    private static func hasSameLayout<Section: Hashable & Sendable, Item: Hashable & Sendable>(
        _ lhs: NSDiffableDataSourceSnapshot<Section, Item>,
        _ rhs: NSDiffableDataSourceSnapshot<Section, Item>,
    ) -> Bool {
        guard lhs.sectionIdentifiers == rhs.sectionIdentifiers else {
            return false
        }
        return lhs.sectionIdentifiers.allSatisfy { section in
            lhs.itemIdentifiers(inSection: section) == rhs.itemIdentifiers(inSection: section)
        }
    }

    private static func captureAnchor<Item: Hashable & Sendable>(
        in tableView: UITableView,
        dataSource: UITableViewDiffableDataSource<some Hashable & Sendable, Item>,
        topItem: Item?,
    ) -> Anchor<Item>? {
        guard tableView.window != nil, tableView.bounds.height > 0 else {
            return nil
        }
        let offset = tableView.contentOffset.y
        let visibleTop = offset + tableView.adjustedContentInset.top
        let visibleRows = (tableView.indexPathsForVisibleRows ?? []).sorted()
        if let topItem, let topIndexPath = dataSource.indexPath(for: topItem),
           visibleRows.contains(topIndexPath)
        {
            return nil
        }
        for indexPath in visibleRows {
            let rect = tableView.rectForRow(at: indexPath)
            guard rect.minY >= visibleTop - 0.5, let item = dataSource.itemIdentifier(for: indexPath) else {
                continue
            }
            return Anchor(item: item, distance: rect.minY - offset)
        }
        return nil
    }

    private static func restore<Item: Hashable & Sendable>(
        _ anchor: Anchor<Item>,
        in tableView: UITableView,
        dataSource: UITableViewDiffableDataSource<some Hashable & Sendable, Item>,
    ) {
        guard let indexPath = dataSource.indexPath(for: anchor.item) else {
            return
        }
        tableView.layoutIfNeeded()
        let rect = tableView.rectForRow(at: indexPath)
        let insets = tableView.adjustedContentInset
        let minimum = -insets.top
        let maximum = max(minimum, tableView.contentSize.height + insets.bottom - tableView.bounds.height)
        let target = min(max(rect.minY - anchor.distance, minimum), maximum)
        guard abs(target - tableView.contentOffset.y) > 0.5 else {
            return
        }
        tableView.contentOffset.y = target
    }
}
