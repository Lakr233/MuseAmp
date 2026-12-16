//
//  AnchoredSnapshotApplierTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

@testable import MuseAmp
import Testing
import UIKit

@MainActor
struct AnchoredSnapshotApplierTests {
    private final class Harness {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let tableView = UITableView(frame: CGRect(x: 0, y: 0, width: 320, height: 480), style: .plain)
        let dataSource: UITableViewDiffableDataSource<Int, String>

        init(items: [String]) {
            tableView.rowHeight = 44
            tableView.estimatedRowHeight = 44
            tableView.contentInsetAdjustmentBehavior = .never
            tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
            dataSource = UITableViewDiffableDataSource(tableView: tableView) { tableView, indexPath, item in
                let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
                cell.textLabel?.text = item
                return cell
            }
            let controller = UIViewController()
            controller.view.addSubview(tableView)
            window.rootViewController = controller
            window.isHidden = false
            dataSource.apply(snapshot(items), animatingDifferences: false)
            tableView.layoutIfNeeded()
        }

        func snapshot(_ items: [String]) -> NSDiffableDataSourceSnapshot<Int, String> {
            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(items, toSection: 0)
            return snapshot
        }

        /// The first row whose top is inside the visible area, and that top
        /// relative to the content offset.
        var firstVisible: (item: String, distance: CGFloat)? {
            tableView.layoutIfNeeded()
            let offset = tableView.contentOffset.y
            for indexPath in (tableView.indexPathsForVisibleRows ?? []).sorted() {
                let rect = tableView.rectForRow(at: indexPath)
                if rect.minY >= offset - 0.5, let item = dataSource.itemIdentifier(for: indexPath) {
                    return (item, rect.minY - offset)
                }
            }
            return nil
        }
    }

    private static let items = (0 ..< 100).map { "row-\($0)" }

    @Test
    func `rows inserted above the visible rows do not move the first visible row`() throws {
        let harness = Harness(items: Self.items)
        harness.tableView.contentOffset.y = 44 * 30 + 10
        let before = try #require(harness.firstVisible)
        #expect(before.item == "row-31")

        let inserted = (0 ..< 5).map { "new-\($0)" } + Self.items
        let applied = AnchoredSnapshotApplier.apply(harness.snapshot(inserted), to: harness.dataSource, in: harness.tableView)

        #expect(applied)
        let after = try #require(harness.firstVisible)
        #expect(after.item == before.item)
        #expect(abs(after.distance - before.distance) < 1)
    }

    @Test
    func `rows removed above the visible rows do not move the first visible row`() throws {
        let harness = Harness(items: Self.items)
        harness.tableView.contentOffset.y = 44 * 40
        let before = try #require(harness.firstVisible)

        let remaining = Array(Self.items.dropFirst(10))
        AnchoredSnapshotApplier.apply(harness.snapshot(remaining), to: harness.dataSource, in: harness.tableView)

        let after = try #require(harness.firstVisible)
        #expect(after.item == before.item)
        #expect(abs(after.distance - before.distance) < 1)
    }

    @Test
    func `an equal snapshot applies nothing`() {
        let harness = Harness(items: Self.items)
        harness.tableView.contentOffset.y = 200
        let applied = AnchoredSnapshotApplier.apply(harness.snapshot(Self.items), to: harness.dataSource, in: harness.tableView)
        #expect(!applied)
        #expect(harness.tableView.contentOffset.y == 200)

        var reconfigured = harness.snapshot(Self.items)
        reconfigured.reconfigureItems(["row-5"])
        #expect(AnchoredSnapshotApplier.apply(reconfigured, to: harness.dataSource, in: harness.tableView))
    }

    @Test
    func `with the header visible the page stays at the top`() {
        let harness = Harness(items: ["header"] + Self.items)
        harness.tableView.contentOffset.y = 0
        let inserted = ["header"] + (0 ..< 5).map { "new-\($0)" } + Self.items
        AnchoredSnapshotApplier.apply(
            harness.snapshot(inserted),
            to: harness.dataSource,
            in: harness.tableView,
            topItem: "header",
        )
        #expect(harness.tableView.contentOffset.y == 0)
        #expect(harness.firstVisible?.item == "header")
    }
}
