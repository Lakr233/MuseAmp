import SnapKit
import UIKit

@MainActor
final class NowPlayingCompactTransportView: NowPlayingTransportView {
    let auxiliaryContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = .clear
        return view
    }()

    private let moreButton: UIButton = {
        let button = UIButton(type: .system)
        PlayerControlButton.configurePlainSymbol(
            on: button,
            systemName: "ellipsis",
            pointSize: 16,
            accessibilityLabel: String(localized: "More"),
        )
        button.showsMenuAsPrimaryAction = true
        // The header and Like stay on top when the menu opens upward.
        button.preferredMenuElementOrder = .fixed
        return button
    }()

    override init(environment: AppEnvironment) {
        super.init(environment: environment)

        let routePickerContainer = detachAuxiliaryButtons()
        let auxiliaryStack = UIStackView(arrangedSubviews: [routePickerContainer, moreButton])
        auxiliaryStack.axis = .horizontal
        auxiliaryStack.alignment = .center
        auxiliaryStack.distribution = .equalSpacing

        moreButton.snp.makeConstraints { make in
            make.size.equalTo(Layout.buttonSize)
        }

        auxiliaryContainerView.addSubview(auxiliaryStack)
        auxiliaryStack.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            make.leading.trailing.equalToSuperview().inset(48)
        }
    }

    override func setSongMenu(_ menu: UIMenu?) {
        super.setSongMenu(menu)
        moreButton.menu = menu
    }
}
