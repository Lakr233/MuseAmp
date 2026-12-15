//
//  TVNowPlayingTransportBar.swift
//  MuseAmpTV
//
//  Prev / Play-Pause / Next control row for the tvOS Now Playing page.
//

import SnapKit
import UIKit

@MainActor
final class TVNowPlayingTransportBar: UIStackView {
    let previousButton: TVTransportButton
    let playPauseButton: TVTransportButton
    let nextButton: TVTransportButton

    private static let symbolConfig = UIImage.SymbolConfiguration(pointSize: 32, weight: .bold)

    override init(frame: CGRect) {
        previousButton = TVTransportButton(
            systemName: "backward.fill",
            symbolConfig: Self.symbolConfig,
            accessibilityLabel: String(localized: "Previous"),
        )
        playPauseButton = TVTransportButton(
            systemName: "play.fill",
            symbolConfig: Self.symbolConfig,
            accessibilityLabel: String(localized: "Play"),
        )
        nextButton = TVTransportButton(
            systemName: "forward.fill",
            symbolConfig: Self.symbolConfig,
            accessibilityLabel: String(localized: "Next"),
        )

        super.init(frame: frame)

        axis = .horizontal
        alignment = .center
        distribution = .fill
        spacing = 64

        addArrangedSubview(previousButton)
        addArrangedSubview(playPauseButton)
        addArrangedSubview(nextButton)
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError()
    }

    func setIsPlaying(_ isPlaying: Bool) {
        playPauseButton.updateImage(
            systemName: isPlaying ? "pause.fill" : "play.fill",
            symbolConfig: Self.symbolConfig,
        )
        playPauseButton.accessibilityLabel = isPlaying ? String(localized: "Pause") : String(localized: "Play")
    }
}

final class TVTransportButton: UIControl {
    private let iconView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.tintColor = .white
        return view
    }()

    private var restingAlpha: CGFloat {
        isFocused ? 1.0 : 0.1
    }

    init(
        systemName: String,
        symbolConfig: UIImage.SymbolConfiguration,
        accessibilityLabel: String,
    ) {
        super.init(frame: .zero)
        self.accessibilityLabel = accessibilityLabel
        updateImage(systemName: systemName, symbolConfig: symbolConfig)
        addSubview(iconView)
        alpha = restingAlpha

        snp.makeConstraints { make in
            make.size.equalTo(48)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        iconView.frame = bounds
    }

    override var canBecomeFocused: Bool {
        true
    }

    override func didUpdateFocus(
        in context: UIFocusUpdateContext,
        with coordinator: UIFocusAnimationCoordinator,
    ) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations {
            self.alpha = self.restingAlpha
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesBegan(presses, with: event)
        guard presses.contains(where: { $0.type == .select }) else { return }
        Interface.animate(duration: 0.1) {
            self.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            self.alpha = 0.5
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesEnded(presses, with: event)
        guard presses.contains(where: { $0.type == .select }) else { return }
        sendActions(for: .primaryActionTriggered)
        restoreAppearance()
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        super.pressesCancelled(presses, with: event)
        restoreAppearance()
    }

    func updateImage(systemName: String, symbolConfig: UIImage.SymbolConfiguration) {
        iconView.image = UIImage(systemName: systemName, withConfiguration: symbolConfig)
    }

    private func restoreAppearance() {
        Interface.animate(duration: 0.15) {
            self.transform = .identity
            self.alpha = self.restingAlpha
        }
    }
}
