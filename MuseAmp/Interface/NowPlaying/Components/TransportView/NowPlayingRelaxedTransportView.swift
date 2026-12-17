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

    /// The playing song's menu, beside the title. The title's long-press
    /// shows the same menu.
    private let moreButton: UIButton = {
        let button = UIButton(type: .system)
        PlayerControlButton.configurePlainSymbol(
            on: button,
            systemName: "ellipsis",
            pointSize: 16,
            accessibilityLabel: String(localized: "More"),
        )
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.accessibilityIdentifier = "nowPlaying.more"
        button.isHidden = true
        return button
    }()

    override init(environment: AppEnvironment) {
        super.init(environment: environment)

        addSubview(moreButton)
        moreButton.snp.makeConstraints { make in
            make.trailing.equalToSuperview()
            make.centerY.equalTo(titleView)
            make.size.equalTo(Layout.buttonSize)
        }
        titleView.snp.remakeConstraints { make in
            make.top.equalToSuperview().offset(Layout.verticalInset).priority(NowPlayingArtworkLayout.contentPriority)
            make.leading.equalToSuperview().priority(.high)
            make.trailing.equalTo(moreButton.snp.leading).offset(-InterfaceStyle.Spacing.xSmall).priority(.high)
        }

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

    override func setSongMenu(_ menu: UIMenu?) {
        super.setSongMenu(menu)
        moreButton.menu = menu
        moreButton.isHidden = menu == nil
    }
}
