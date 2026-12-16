import Combine
import UIKit

@MainActor
final class ProgressTrackView: UIView {
    private(set) var isScrubbing = false

    var progress: CGFloat = 0 {
        didSet {
            guard !isScrubbing else { return }
            scrubbingProgress = progress
            updateFillLayout()
        }
    }

    private let playbackController: PlaybackController
    private var cancellables: Set<AnyCancellable> = []
    private let feedbackGenerator = UIImpactFeedbackGenerator(style: .soft)
    private let fillView = UIView()
    private var currentTrackID = ""
    private var currentDuration: TimeInterval = 0
    private var scrubbingProgress: CGFloat = 0

    init(playbackController: PlaybackController) {
        self.playbackController = playbackController
        super.init(frame: .zero)
        for view in [self, fillView] {
            view.clipsToBounds = true
            view.layer.cornerCurve = .continuous
            view.layer.cornerRadius = 4
        }
        backgroundColor = UIColor(white: 1.0, alpha: 0.1)
        fillView.backgroundColor = .white
        addSubview(fillView)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
        bindDataSource()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        bounds.insetBy(dx: -16, dy: -16).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fillView.frame = CGRect(x: 0, y: 0, width: bounds.width * scrubbingProgress, height: bounds.height)
    }

    func cancelScrubbing() {
        guard isScrubbing else { return }
        isScrubbing = false
        scrubbingProgress = progress
        updateFillLayout()
    }

    private func applyPlaybackState(trackID: String, currentTime: TimeInterval, duration: TimeInterval) {
        let trackDidChange = currentTrackID != trackID
        let progressValue: CGFloat = duration > 0
            ? CGFloat(min(max(currentTime / duration, 0), 1))
            : 0

        if trackDidChange {
            isScrubbing = false
        }

        progress = progressValue
        currentTrackID = trackID
        currentDuration = duration
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard bounds.width > 0 else { return }
        let clampedProgress = min(max(gesture.location(in: self).x / bounds.width, 0), 1)

        switch gesture.state {
        case .began:
            isScrubbing = true
            scrubbingProgress = progress
            updateFillLayout()
            feedbackGenerator.prepare()
            feedbackGenerator.impactOccurred(intensity: 0.8)
        case .changed:
            scrubbingProgress = clampedProgress
            updateFillLayout()
        case .ended:
            isScrubbing = false
            scrubbingProgress = clampedProgress
            updateFillLayout()
            feedbackGenerator.impactOccurred(intensity: 0.55)
            guard currentDuration > 0 else { return }
            playbackController.seek(to: currentDuration * clampedProgress)
        case .cancelled, .failed:
            cancelScrubbing()
        default:
            break
        }
    }

    private func bindDataSource() {
        Publishers.CombineLatest(playbackController.$snapshot, playbackController.playbackTimeSubject)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot, time in
                self?.applyPlaybackState(
                    trackID: snapshot.currentTrack?.id ?? "",
                    currentTime: time.currentTime,
                    duration: time.duration,
                )
            }
            .store(in: &cancellables)
    }

    private func updateFillLayout() {
        setNeedsLayout()
        Interface.quickAnimate { self.layoutIfNeeded() }
    }
}
