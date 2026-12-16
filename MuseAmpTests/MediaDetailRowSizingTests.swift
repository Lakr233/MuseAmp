@testable import MuseAmp
import Testing
import UIKit

// MARK: - Detail Rows After a Size-Class Change

@Suite(.serialized)
@MainActor
struct MediaDetailRowSizingTests {
    @Test
    func `A row is measured again when its cell switches between stacked and side by side`() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        let page = StackingDetailPage()
        window.rootViewController = page
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()

        let indexPath = IndexPath(row: 0, section: 0)
        let stackedHeight = page.tableView.rectForRow(at: indexPath).height
        #expect(stackedHeight >= 2 * StackingCell.blockSide)
        let cell = try #require(page.tableView.cellForRow(at: indexPath) as? StackingCell)

        // What the album and playlist header cells do when the size class
        // changes under a page that stays open across a resize or a fold.
        cell.stack.axis = .horizontal

        var height = stackedHeight
        for _ in 0 ..< 40 where height >= stackedHeight {
            try await Task.sleep(for: .milliseconds(50))
            page.tableView.layoutIfNeeded()
            height = page.tableView.rectForRow(at: indexPath).height
        }
        #expect(height < 2 * StackingCell.blockSide)
    }
}

private final class StackingDetailPage: MediaDetailViewController, UITableViewDataSource {
    init() {
        super.init(tableStyle: .plain)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(StackingCell.self, forCellReuseIdentifier: StackingCell.reuseID)
        tableView.dataSource = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 44
        configureDetailTableView()
    }

    func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        1
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        tableView.dequeueReusableCell(withIdentifier: StackingCell.reuseID, for: indexPath)
    }
}

/// Two fixed blocks in a stack: one block tall side by side, two stacked.
private final class StackingCell: UITableViewCell {
    static let reuseID = "StackingCell"
    static let blockSide: CGFloat = 100

    let stack = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        for _ in 0 ..< 2 {
            let block = UIView()
            block.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                block.widthAnchor.constraint(equalToConstant: Self.blockSide),
                block.heightAnchor.constraint(equalToConstant: Self.blockSide),
            ])
            stack.addArrangedSubview(block)
        }
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }
}
