import Combine
import MuseAmpPlayerKit
import SnapKit
import UIKit

@MainActor
final class TVRootViewController: UIViewController {
    private let context: TVAppContext
    private let sessionStateAdapter: TVSessionStateAdapter
    private var cancellables: Set<AnyCancellable> = []

    private let backgroundView = TVRootBackgroundView()
    private let qrPairingView = TVQRPairingView()
    private let transferProgressView = TVTransferProgressView()
    private let nowPlayingController: TVNowPlayingController

    private var previousState: TVSessionStateAdapter.SessionState?
    private var didResumePlaybackAfterBoot = false
    private var lastBackgroundTrackID: String?
    private var playbackWasActive = false
    private var connectingAlert: UIAlertController?

    init(context: TVAppContext) {
        self.context = context
        sessionStateAdapter = TVSessionStateAdapter(context: context)
        nowPlayingController = TVNowPlayingController(context: context)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupViewHierarchy()
        setupLayout()
        view.layoutIfNeeded()
        bindPlayback()
        qrPairingView.onSenderSelected = { [weak self] device in
            self?.beginConnection(to: device)
        }
        sessionStateAdapter.onStateChanged = { [weak self] in
            self?.reloadContent()
        }
        sessionStateAdapter.activate()
        reloadContent()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        presentPendingSessionAlertIfNeeded()
        resumePlaybackAfterBoot()
    }

    private func resumePlaybackAfterBoot() {
        guard !didResumePlaybackAfterBoot else { return }
        didResumePlaybackAfterBoot = true

        guard context.playbackController.latestSnapshot.state == .paused else { return }

        nowPlayingController.view.alpha = 0
        context.playbackController.togglePlayPause()
        Interface.animate(duration: 0.5) {
            self.nowPlayingController.view.alpha = 1
        }
    }

    // MARK: - State Reload

    func reloadContent() {
        sessionStateAdapter.syncReceiverAvailability()

        let currentState = sessionStateAdapter.sessionState
        let needsCrossfade = previousState == .playing && currentState != .playing
        previousState = currentState

        let applyState = {
            switch currentState {
            case .awaitingUpload, .failed:
                self.qrPairingView.configure(qrPayload: self.sessionStateAdapter.receiverHandshakePayload())
                self.qrPairingView.updateDiscoveredSenders(self.sessionStateAdapter.discoveredDevices)
            case .receivingTracks:
                if let content = self.sessionStateAdapter.receivingTracksContent {
                    self.transferProgressView.configure(content: content)
                }
            case .playing:
                break
            }
            self.applyPanelVisibility(for: currentState)
        }

        if let snapshot = needsCrossfade ? view.snapshotView(afterScreenUpdates: false) : nil {
            view.addSubview(snapshot)
            snapshot.frame = view.bounds
            snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            applyState()
            Interface.animate(duration: 0.35, options: .curveEaseInOut) {
                snapshot.alpha = 0
            } completion: { _ in
                snapshot.removeFromSuperview()
                self.setNeedsFocusUpdate()
                self.updateFocusIfNeeded()
            }
        } else {
            applyState()
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }

        if case let .failed(message) = currentState {
            if sessionStateAdapter.isDisconnectedTransfer {
                presentTransferDisconnectedAlert(message: message)
            } else {
                presentFailureAlert(title: String(localized: "Transfer Failed"), message: message)
            }
        }

        if view.window != nil {
            presentPendingSessionAlertIfNeeded()
        }
    }

    // MARK: - State Transitions

    private func applyPanelVisibility(for state: TVSessionStateAdapter.SessionState) {
        let showPairing = switch state {
        case .awaitingUpload, .failed: true
        case .receivingTracks, .playing: false
        }
        let showProgress = state == .receivingTracks

        qrPairingView.isHidden = !showPairing
        qrPairingView.isUserInteractionEnabled = showPairing
        if showPairing || state == .playing {
            qrPairingView.transform = .identity
            qrPairingView.alpha = 1
        }

        transferProgressView.isHidden = !showProgress
        if showProgress || state == .playing {
            transferProgressView.transform = .identity
            transferProgressView.alpha = 1
        }

        nowPlayingController.view.isHidden = state != .playing
    }

    private func slideToProgress(completion: @escaping () -> Void) {
        qrPairingView.isUserInteractionEnabled = false
        transferProgressView.isHidden = false
        transferProgressView.transform = CGAffineTransform(translationX: view.bounds.width, y: 0)
        transferProgressView.alpha = 0

        Interface.smoothSpringAnimate {
            self.qrPairingView.transform = CGAffineTransform(translationX: -self.view.bounds.width * 0.3, y: 0)
            self.qrPairingView.alpha = 0
            self.transferProgressView.transform = .identity
            self.transferProgressView.alpha = 1
        } completion: { _ in
            self.qrPairingView.isHidden = true
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
            completion()
        }
    }

    // MARK: - Focus

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        switch sessionStateAdapter.sessionState {
        case .awaitingUpload, .failed: [qrPairingView]
        case .receivingTracks: [transferProgressView]
        case .playing: [nowPlayingController]
        }
    }

    // MARK: - View Setup

    private func setupViewHierarchy() {
        view.addSubview(backgroundView)
        view.addSubview(qrPairingView)
        view.addSubview(transferProgressView)

        addChild(nowPlayingController)
        view.addSubview(nowPlayingController.view)
        nowPlayingController.didMove(toParent: self)

        transferProgressView.isHidden = true
    }

    private func setupLayout() {
        backgroundView.snp.makeConstraints { $0.edges.equalToSuperview() }
        nowPlayingController.view.snp.makeConstraints { $0.edges.equalToSuperview() }
        for panel: UIStackView in [qrPairingView, transferProgressView] {
            panel.snp.makeConstraints { make in
                make.center.equalToSuperview()
                make.width.equalToSuperview().inset(32)
                make.height.lessThanOrEqualToSuperview()
            }
        }
    }

    private func bindPlayback() {
        context.playbackController.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                guard let self else { return }

                if snapshot.currentTrack != nil {
                    playbackWasActive = true
                }

                if playbackWasActive,
                   snapshot.currentTrack == nil,
                   snapshot.queue.isEmpty,
                   snapshot.state == .idle,
                   context.currentSessionManifest != nil
                {
                    playbackWasActive = false
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if await !context.playCurrentSession() {
                            await context.clearSessionLibrary()
                        }
                    }
                }

                reloadContent()
                let trackID = snapshot.currentTrack?.id
                guard trackID != lastBackgroundTrackID else { return }
                lastBackgroundTrackID = trackID
                backgroundView.updateForArtwork(url: snapshot.currentTrack?.artworkURL)
            }
            .store(in: &cancellables)
    }

    // MARK: - Connection

    private func beginConnection(to device: DiscoveredDevice) {
        let alert = UIAlertController(
            title: String(localized: "Connecting…"),
            message: String(localized: "Authenticating with \(device.deviceName)"),
            preferredStyle: .alert,
        )
        connectingAlert = alert
        present(alert, animated: true)

        sessionStateAdapter.onConnectResult = { [weak self] success, errorMessage in
            guard let self, let presented = connectingAlert else { return }
            connectingAlert = nil
            presented.dismiss(animated: true) {
                guard success else {
                    self.presentFailureAlert(
                        title: String(localized: "Authentication Failed"),
                        message: errorMessage ?? String(localized: "Authentication failed."),
                    )
                    return
                }
                self.slideToProgress {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        self.sessionStateAdapter.proceedWithTransfer()
                    }
                }
            }
        }

        sessionStateAdapter.connect(to: device, password: context.pairingCode)
    }

    // MARK: - Alerts

    private func presentAlert(title: String, message: String, actions: [UIAlertAction]) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        actions.forEach(alert.addAction)
        present(alert, animated: true)
    }

    private func presentFailureAlert(title: String, message: String) {
        presentAlert(title: title, message: message, actions: [
            UIAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in
                self?.sessionStateAdapter.refreshDiscovery()
            },
        ])
    }

    private func presentTransferDisconnectedAlert(message: String) {
        presentAlert(title: String(localized: "Transfer Interrupted"), message: message, actions: [
            UIAlertAction(title: String(localized: "Retry"), style: .default) { [weak self] _ in
                self?.sessionStateAdapter.retryTransfer()
            },
            UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
                self?.sessionStateAdapter.refreshDiscovery()
            },
        ])
    }

    private func presentPendingSessionAlertIfNeeded() {
        guard presentedViewController == nil, let alert = context.takePendingSessionAlert() else { return }
        presentAlert(
            title: alert.title,
            message: alert.message,
            actions: [UIAlertAction(title: String(localized: "OK"), style: .default)],
        )
    }

    // MARK: - Menu Button

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .menu }), presentedViewController == nil else {
            super.pressesBegan(presses, with: event)
            return
        }

        switch sessionStateAdapter.sessionState {
        case .playing:
            presentAlert(
                title: String(localized: "Leave Playlist Session"),
                message: String(localized: "Leaving deletes the transferred playlist from this Apple TV and returns to the receive screen."),
                actions: [
                    UIAlertAction(title: String(localized: "Cancel"), style: .cancel),
                    UIAlertAction(title: String(localized: "Delete Playlist"), style: .destructive) { [weak self] _ in
                        self?.sessionStateAdapter.resetSession()
                    },
                ],
            )
        case .receivingTracks:
            presentAlert(
                title: String(localized: "Cancel Transfer?"),
                message: String(localized: "This will stop the current transfer and return to the pairing screen."),
                actions: [
                    UIAlertAction(title: String(localized: "Continue Transfer"), style: .cancel),
                    UIAlertAction(title: String(localized: "Cancel Transfer"), style: .destructive) { [weak self] _ in
                        self?.sessionStateAdapter.cancelTransfer()
                    },
                ],
            )
        case .awaitingUpload, .failed:
            super.pressesBegan(presses, with: event)
        }
    }
}
