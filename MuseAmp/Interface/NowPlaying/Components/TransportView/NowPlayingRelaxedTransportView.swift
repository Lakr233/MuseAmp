import SnapKit
import UIKit

@MainActor
final class NowPlayingRelaxedTransportView: NowPlayingTransportView {
    let segmentedControl: UISegmentedControl = {
        let control = UISegmentedControl(items: [
            String(localized: "Lyrics"),
            String(localized: "Queue"),
        ])
        control.selectedSegmentIndex = 0
        control.backgroundColor = .clear

        let clearImage = UIImage()
        for state: UIControl.State in [.normal, .selected, .highlighted] {
            control.setBackgroundImage(clearImage, for: state, barMetrics: .default)
        }
        let dividerPairs: [(UIControl.State, UIControl.State)] = [
            (.normal, .normal),
            (.selected, .normal),
            (.normal, .selected),
        ]
        for (left, right) in dividerPairs {
            control.setDividerImage(clearImage, forLeftSegmentState: left, rightSegmentState: right, barMetrics: .default)
        }

        let font = UIFont.systemFont(ofSize: 15, weight: .regular)
        let titleStyles: [(UIControl.State, UIColor)] = [
            (.normal, UIColor.white.withAlphaComponent(0.4)),
            (.selected, .white),
        ]
        for (state, color) in titleStyles {
            control.setTitleTextAttributes([.foregroundColor: color, .font: font], for: state)
        }
        return control
    }()

    override init(environment: AppEnvironment) {
        super.init(environment: environment)

        configureLabelStyle(
            titleFont: .systemFont(ofSize: 15, weight: .semibold),
            artistFont: .systemFont(ofSize: 15, weight: .regular),
        )

        let container = UIView()
        container.addSubview(segmentedControl)
        segmentedControl.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.size.equalTo(CGSize(width: 180, height: 32))
            make.top.bottom.equalToSuperview()
        }

        installSupplementaryView(container, spacing: 12)
    }
}
