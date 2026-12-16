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
        tableView.applySoftEdgeEffects()
        view.addSubview(tableView)
        tableView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }
}
