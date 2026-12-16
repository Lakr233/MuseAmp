import Combine
import UIKit

@MainActor
class PlayerControlButton: UIButton {
    let playbackController: PlaybackController
    var controlCancellables = Set<AnyCancellable>()
    let feedbackGenerator = UIImpactFeedbackGenerator(style: .light)

    init(playbackController: PlaybackController) {
        self.playbackController = playbackController
        super.init(frame: .zero)
        addTarget(self, action: #selector(didTap), for: .touchUpInside)
        bindState()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc func didTap() {
        feedbackGenerator.impactOccurred()
    }

    func bindState() {}

    func configureSymbol(systemName: String, pointSize: CGFloat, accessibilityLabel: String) {
        Self.configurePlainSymbol(
            on: self,
            systemName: systemName,
            pointSize: pointSize,
            accessibilityLabel: accessibilityLabel,
        )
    }

    func setAvailable(_ isAvailable: Bool) {
        isEnabled = isAvailable
        alpha = isAvailable ? 1 : NowPlayingTransportView.Layout.unavailableTransportButtonAlpha
    }

    static func configurePlainSymbol(
        on button: UIButton,
        systemName: String,
        pointSize: CGFloat,
        accessibilityLabel: String,
    ) {
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = .white
        configuration.contentInsets = .zero
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: pointSize,
            weight: .regular,
        )
        // UIKit draws a disabled symbol in the dark tertiary label color, which
        // disappears on the artwork background. `setAvailable` dims instead.
        configuration.imageColorTransformer = UIConfigurationColorTransformer { [weak button] color in
            button?.isEnabled == false ? .white : color
        }
        button.configuration = configuration
        button.tintColor = .white
        button.setImage(UIImage(systemName: systemName), for: .normal)
        button.accessibilityLabel = accessibilityLabel
    }
}

final class FavoritePlayerControlButton: PlayerControlButton {
    override init(playbackController: PlaybackController) {
        super.init(playbackController: playbackController)
        configureSymbol(systemName: "heart", pointSize: 16, accessibilityLabel: String(localized: "Favorite"))
    }

    override func didTap() {
        super.didTap()
        _ = playbackController.toggleLikedCurrentTrack()
    }

    override func bindState() {
        playbackController.$snapshot
            .map { ($0.currentTrack != nil, $0.isCurrentTrackLiked) }
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] hasTrack, isLiked in
                self?.setAvailable(hasTrack)
                self?.setImage(UIImage(systemName: isLiked ? "heart.fill" : "heart"), for: .normal)
            }
            .store(in: &controlCancellables)
    }
}

final class NextPlayerControlButton: PlayerControlButton {
    override init(playbackController: PlaybackController) {
        super.init(playbackController: playbackController)
        configureSymbol(systemName: "forward.fill", pointSize: 20, accessibilityLabel: String(localized: "Next"))
    }

    override func didTap() {
        super.didTap()
        playbackController.next()
    }

    override func bindState() {
        playbackController.$snapshot
            .map(NowPlayingContentMapper.isNextAvailable(for:))
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isAvailable in
                self?.setAvailable(isAvailable)
            }
            .store(in: &controlCancellables)
    }
}

final class PlayPausePlayerControlButton: PlayerControlButton {
    override init(playbackController: PlaybackController) {
        super.init(playbackController: playbackController)
        configureSymbol(systemName: "pause.fill", pointSize: 30, accessibilityLabel: String(localized: "Play Pause"))
    }

    override func didTap() {
        super.didTap()
        playbackController.togglePlayPause()
    }

    override func bindState() {
        playbackController.$snapshot
            .map { ($0.currentTrack != nil, NowPlayingContentMapper.isPlaying(for: $0.state)) }
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] hasTrack, isPlaying in
                self?.setAvailable(hasTrack)
                self?.setImage(UIImage(systemName: isPlaying ? "pause.fill" : "play.fill"), for: .normal)
            }
            .store(in: &controlCancellables)
    }
}

final class PreviousPlayerControlButton: PlayerControlButton {
    override init(playbackController: PlaybackController) {
        super.init(playbackController: playbackController)
        configureSymbol(systemName: "backward.fill", pointSize: 20, accessibilityLabel: String(localized: "Previous"))
    }

    override func didTap() {
        super.didTap()
        playbackController.previous()
    }

    override func bindState() {
        // Previous restarts the track once it passes 3 s, so the button also
        // follows time ticks, which do not republish the snapshot.
        let timeUpdates = playbackController.playbackTimeSubject
            .map { [playbackController] time in
                playbackController.latestSnapshot.withTime(time.currentTime, duration: time.duration)
            }
        playbackController.$snapshot
            .merge(with: timeUpdates)
            .map { $0.currentTrack != nil && NowPlayingContentMapper.isPreviousAvailable(for: $0) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isAvailable in
                self?.setAvailable(isAvailable)
            }
            .store(in: &controlCancellables)
    }
}
