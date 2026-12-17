import SnapKit
import UIKit

@MainActor
class MediaDetailViewController: UIViewController {
    let tableView: UITableView

    init(tableStyle: UITableView.Style) {
        tableView = UITableView(frame: UIScreen.main.bounds, style: tableStyle)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        // The footer row has space below its text.
        tableView.updateSoftEdgeClearance(in: self, contentMargin: 40)
    }

    func configureDetailTableView(backgroundColor: UIColor = .systemBackground) {
        tableView.separatorStyle = .none
        tableView.backgroundColor = backgroundColor
        // The header cells stack their content side by side in a regular
        // width and on top of each other in a compact one. A resize or a
        // fold can change the size class after the row was measured, and a
        // kept page then shows the other layout's height with the first
        // rows over the header. Measure a row again when the constraints
        // inside its cell change.
        tableView.selfSizingInvalidation = .enabledIncludingConstraints
        tableView.applySoftEdgeEffects()
        view.addSubview(tableView)
        tableView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }
}
