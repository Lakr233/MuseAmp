import LNPopupController
import SnapKit
import SwifterSwift
import UIKit

@MainActor
class NowPlayingTransportView: UIView {
    nonisolated enum Layout {
        static let verticalInset: CGFloat = 12
        static let verticalContentSpacing: CGFloat = 12
        static let titleToProgressSpacing: CGFloat = 32
        static let progressSpacing: CGFloat = 10
        static let transportSpacing: CGFloat = 12
        static let buttonSize: CGFloat = 44
        static let unavailableTransportButtonAlpha: CGFloat = 0.3
    }

    nonisolated enum Palette {
        static let primaryText = UIColor.white
        static let secondaryText = UIColor.white.withAlphaComponent(0.76)
    }

    let titleView: NowPlayingTransportTitleView
    let progressTrackView: ProgressTrackView
    let playbackTimeRowView: NowPlayingPlaybackTimeRowView
    let routePickerContainer: NowPlayingRoutePickerContainerView

    let titleJumpButton: UIButton = {
        let button = UIButton(type: .system)
        button.backgroundColor = .clear
        button.tintColor = .clear
        button.accessibilityLabel = String(localized: "Show in Album")
        button.accessibilityHint = String(localized: "Opens the album page for the current song")
        return button
    }()

    let progressColumn: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .vertical
        stackView.alignment = .fill
        stackView.spacing = Layout.progressSpacing
        return stackView
    }()

    let transportStack: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.distribution = .fillEqually
        stackView.spacing = Layout.transportSpacing
        return stackView
    }()

    lazy var favoriteButton = FavoritePlayerControlButton(playbackController: environment.playbackController)
    lazy var previousButton = PreviousPlayerControlButton(playbackController: environment.playbackController)
    lazy var playPauseButton = PlayPausePlayerControlButton(playbackController: environment.playbackController)
    lazy var nextButton = NextPlayerControlButton(playbackController: environment.playbackController)

    let environment: AppEnvironment
    var transportBottomConstraint: Constraint?

    init(environment: AppEnvironment) {
        self.environment = environment
        let playbackController = environment.playbackController
        titleView = NowPlayingTransportTitleView(playbackController: playbackController)
        progressTrackView = ProgressTrackView(playbackController: playbackController)
        playbackTimeRowView = NowPlayingPlaybackTimeRowView(playbackController: playbackController)
        routePickerContainer = NowPlayingRoutePickerContainerView(playbackController: playbackController)
        super.init(frame: .zero)
        backgroundColor = .clear
        setupLayout()
        titleJumpButton.addTarget(self, action: #selector(navigateToCurrentAlbum), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func configureLabelStyle(titleFont: UIFont, artistFont: UIFont) {
        titleView.configureLabelStyle(titleFont: titleFont, artistFont: artistFont)
    }

    func setSongMenu(_ menu: UIMenu?) {
        titleJumpButton.menu = menu
    }

    func setAnimationsSuspended(_ suspended: Bool) {
        titleView.setAnimationsSuspended(suspended)

        if progressTrackView.isScrubbing {
            progressTrackView.cancelScrubbing()
            setNeedsLayout()
            layoutIfNeeded()
        }

        guard suspended else { return }
        removeAnimationsRecursively()
    }

    func detachAuxiliaryButtons() -> NowPlayingRoutePickerContainerView {
        favoriteButton.removeFromSuperview()
        routePickerContainer.removeFromSuperview()
        return routePickerContainer
    }

    func installSupplementaryView(
        _ view: UIView,
        spacing: CGFloat = NowPlayingArtworkLayout.contentSpacing,
    ) {
        transportBottomConstraint?.deactivate()
        addSubview(view)

        view.snp.makeConstraints { make in
            make.top.equalTo(transportStack.snp.bottom).offset(spacing).priority(NowPlayingArtworkLayout.contentPriority)
            make.leading.trailing.equalToSuperview().priority(.high)
            transportBottomConstraint = make.bottom.equalToSuperview()
                .offset(-Layout.verticalInset)
                .priority(NowPlayingArtworkLayout.contentPriority)
                .constraint
        }
    }

    private func setupLayout() {
        addSubview(titleView)
        addSubview(titleJumpButton)

        progressColumn.addArrangedSubview(progressTrackView)
        progressColumn.addArrangedSubview(playbackTimeRowView)
        addSubview(progressColumn)

        let transportItems: [UIView] = [
            favoriteButton,
            previousButton,
            playPauseButton,
            nextButton,
            routePickerContainer,
        ]
        for item in transportItems {
            transportStack.addArrangedSubview(item)
            item.snp.makeConstraints { make in
                make.height.equalTo(Layout.buttonSize)
            }
        }
        addSubview(transportStack)

        titleView.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(Layout.verticalInset).priority(NowPlayingArtworkLayout.contentPriority)
            make.leading.trailing.equalToSuperview().priority(.high)
        }
        titleJumpButton.snp.makeConstraints { make in
            make.edges.equalTo(titleView)
        }
        progressTrackView.snp.makeConstraints { make in
            make.height.equalTo(8)
        }
        progressColumn.snp.makeConstraints { make in
            make.top.equalTo(titleView.snp.bottom).offset(Layout.titleToProgressSpacing).priority(NowPlayingArtworkLayout.contentPriority)
            make.leading.trailing.equalToSuperview().priority(.high)
        }
        transportStack.snp.makeConstraints { make in
            make.top.equalTo(progressColumn.snp.bottom).offset(Layout.verticalContentSpacing).priority(NowPlayingArtworkLayout.contentPriority)
            make.leading.trailing.equalToSuperview().priority(.high)
            make.height.equalTo(Layout.buttonSize).priority(NowPlayingArtworkLayout.contentPriority)
            transportBottomConstraint = make.bottom.equalToSuperview()
                .offset(-Layout.verticalInset)
                .priority(NowPlayingArtworkLayout.contentPriority)
                .constraint
        }
    }

    @objc func navigateToCurrentAlbum() {
        guard let track = environment.playbackController.snapshot.currentTrack,
              let ownerViewController = parentViewController,
              let mainController = window?.rootViewController as? MainController
        else {
            return
        }

        // Push once the popup has closed, instead of after a fixed delay.
        let pushAlbum = { [weak mainController] in
            guard let mainController else { return }
            let navigationController: UINavigationController? = if mainController.currentLayoutMode == .compact {
                mainController.compactTabBarController.selectedViewController as? UINavigationController
            } else {
                mainController.activeContentNavigationController
            }
            guard let navigationController else { return }
            LibraryNavigator.open(
                .album(AlbumReference(playbackTrack: track)),
                in: navigationController,
                environment: mainController.environment,
            )
        }
        guard let container = ownerViewController.popupPresentationContainer else {
            pushAlbum()
            return
        }
        container.closePopup(animated: true, completion: pushAlbum)
    }
}
