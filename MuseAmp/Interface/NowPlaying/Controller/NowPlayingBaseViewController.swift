//
//  NowPlayingBaseViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import ConfigurableKit
import Foundation
import LNPopupController
import MuseAmpPlayerKit
import SnapKit
import UIKit

/// What Now Playing shows of a playback snapshot. It is refreshed only when
/// one of these values changes, so it leaves the queue out on purpose: read
/// the queue from `playbackController.latestSnapshot`.
nonisolated struct NowPlayingPresentationState: Equatable {
    let currentTrack: PlaybackTrack?
    let state: PlaybackState
    let isCurrentTrackLiked: Bool
    let outputDevice: PlaybackOutputDevice?

    init(snapshot: PlaybackSnapshot) {
        currentTrack = snapshot.currentTrack
        state = snapshot.state
        isCurrentTrackLiked = snapshot.isCurrentTrackLiked
        outputDevice = snapshot.outputDevice
    }
}

@MainActor
class NowPlayingBaseViewController: UIViewController {
    let environment: AppEnvironment
    let backgroundView = NowPlayingArtworkBackgroundView()
    lazy var artworkBackgroundCoordinator = NowPlayingArtworkBackgroundCoordinator(
        backgroundView: backgroundView,
        logOwner: String(describing: type(of: self)),
        currentArtworkURL: { [weak self] in
            self?.currentPresentation.currentTrack?.artworkURL
        },
    )
    /// Holds the selected page. The root passes the same one to the compact
    /// and the relaxed controller, so a fold keeps the page that was open.
    let controlIslandViewModel: NowPlayingControlIslandViewModel
    lazy var playlistMenuProvider = AddToPlaylistMenuProvider(
        playlistStore: environment.playlistStore,
        viewController: self,
    )
    lazy var songContextMenuProvider = SongContextMenuProvider(
        playlistMenuProvider: playlistMenuProvider,
        lyricsReloadService: environment.lyricsReloadService,
        viewController: self,
    )

    var cancellables: Set<AnyCancellable> = []
    private(set) var currentPresentation = NowPlayingPresentationState(snapshot: .empty)
    private(set) var isInterfaceSuspended = false
    private(set) var isNowPlayingSurfaceVisible = false

    private var lastPresentedTrackID: String?
    private var lastPresentedArtworkURL: URL?
    private var isHoldingLyricsScreenAwake = false
    private var shuffleFeedbackTask: Task<Void, Never>?
    private nonisolated(unsafe) var lifecycleObservers: [NSObjectProtocol] = []

    var queueSectionView: NowPlayingListSectionView {
        fatalError("Subclass must provide queueSectionView")
    }

    var artworkSectionView: NowPlayingCenterSectionView {
        fatalError("Subclass must provide artworkSectionView")
    }

    var transportView: NowPlayingTransportView {
        fatalError("Subclass must provide transportView")
    }

    var isShowingLyrics: Bool {
        false
    }

    init(
        environment: AppEnvironment,
        controlIslandViewModel: NowPlayingControlIslandViewModel = NowPlayingControlIslandViewModel(),
    ) {
        self.environment = environment
        self.controlIslandViewModel = controlIslandViewModel
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    deinit {
        shuffleFeedbackTask?.cancel()
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        .fade
    }

    override func viewForPopupTransition(
        from _: UIViewController.PopupPresentationState,
        to _: UIViewController.PopupPresentationState,
    ) -> UIView? {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.addSubview(backgroundView)
        backgroundView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        artworkBackgroundCoordinator.applyIdleBackground()

        installContent()
        bindArtworkLoaded()
        bindQueueActions()
        bindContentSelector()
        bindQueueSnapshot()
        bindApplicationLifecycle()
        bindCleanSongTitlePreference()

        currentPresentation = NowPlayingPresentationState(snapshot: environment.playbackController.snapshot)
        applyCurrentPlaybackPresentation()
        bindPlaybackSnapshot()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isNowPlayingSurfaceVisible = true
        refreshLyricsScreenAwakeHold()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isNowPlayingSurfaceVisible = false
        refreshLyricsScreenAwakeHold()
    }

    func installContent() {}

    func handleContentSelectorChange(_: NowPlayingControlIslandViewModel.ContentSelector) {}

    func refreshPlayingContent(animated _: Bool) {}

    func animateTrackTransitionIfNeeded(shouldAnimate _: Bool) {}

    func hidePopupCloseButton() {
        let popupContentView = popupPresentationContainer?.popupContentView
        popupContentView?.popupCloseButtonStyle = .none
        popupContentView?.popupCloseButton.isHidden = true
    }

    func prepareForPopupOpen() {
        AppLog.info(self, "prepareForPopupOpen isPlaying=\(currentPresentation.state == .playing)")
        loadViewIfNeeded()
        refreshPlayingContent(animated: false)
        artworkBackgroundCoordinator.update(
            using: NowPlayingContentMapper.makeBackgroundSource(for: currentPresentation.currentTrack),
        )
        hidePopupCloseButton()
    }

    func setInterfaceSuspended(_ suspended: Bool) {
        guard isInterfaceSuspended != suspended else { return }
        isInterfaceSuspended = suspended
        transportView.setAnimationsSuspended(suspended)
        backgroundView.setAnimationSuspended(suspended)

        if suspended {
            artworkBackgroundCoordinator.cancel()
            cancelShuffleFeedback()
            return
        }

        applyCurrentPlaybackPresentation()
    }

    func refreshLyricsScreenAwakeHold() {
        let shouldHold = isNowPlayingSurfaceVisible && isShowingLyrics
        guard shouldHold != isHoldingLyricsScreenAwake else { return }
        isHoldingLyricsScreenAwake = shouldHold
        environment.screenAwakeCoordinator.setActive(shouldHold, for: .lyricsVisible)
    }

    func applyPresentationSnapshot(_ snapshot: PlaybackSnapshot) {
        currentPresentation = NowPlayingPresentationState(snapshot: snapshot)
        guard !isInterfaceSuspended else { return }

        let nextTrackID = snapshot.currentTrack?.id
        let nextArtworkURL = snapshot.currentTrack?.artworkURL
        let trackDidChange = lastPresentedTrackID != nextTrackID
        let artworkDidChange = lastPresentedArtworkURL != nextArtworkURL

        lastPresentedTrackID = nextTrackID
        lastPresentedArtworkURL = nextArtworkURL

        guard trackDidChange || artworkDidChange else { return }

        refreshPlayingContent(animated: trackDidChange)
        artworkBackgroundCoordinator.update(
            using: NowPlayingContentMapper.makeBackgroundSource(for: snapshot.currentTrack),
        )
        animateTrackTransitionIfNeeded(shouldAnimate: trackDidChange)
    }

    func makeBaseTransportSongMenu(for track: PlaybackTrack) -> UIMenu {
        songContextMenuProvider.menu(
            title: track.title,
            for: track.playlistEntry,
            configuration: .init(
                showInAlbum: { [weak self] in
                    self?.mainController?.openFromNowPlaying(.album(AlbumReference(playbackTrack: track)))
                },
                goToArtist: ArtistMenuProvider.goToArtist(
                    forTrackID: track.id,
                    artistName: track.artistName,
                    environment: environment,
                ) { [weak self] artist in
                    self?.mainController?.openFromNowPlaying(.artist(artist))
                },
                libraryActions: [
                    UIAction(
                        title: String(localized: "Show Playback Queue"),
                        image: UIImage(systemName: "list.bullet"),
                    ) { [weak self] _ in
                        self?.controlIslandViewModel.setContentSelector(.queue)
                    },
                ],
                lyricsActionsBeforeReload: [
                    UIAction(
                        title: String(localized: "Show Lyrics"),
                        image: UIImage(systemName: "text.quote"),
                    ) { [weak self] _ in
                        self?.controlIslandViewModel.setContentSelector(.lyrics)
                    },
                ],
            ),
        )
    }
}

extension NowPlayingBaseViewController {
    /// The root, which closes the player before it opens a library page.
    var mainController: MainController? {
        (view.window?.rootViewController ?? presentingViewController?.view.window?.rootViewController) as? MainController
    }
}

private extension NowPlayingBaseViewController {
    /// Redraws the track and artwork background from `currentPresentation`
    /// without animation. Snapshots arriving while suspended are only recorded,
    /// so this also runs when the interface resumes.
    func applyCurrentPlaybackPresentation() {
        let track = currentPresentation.currentTrack
        lastPresentedTrackID = track?.id
        lastPresentedArtworkURL = track?.artworkURL
        refreshPlayingContent(animated: false)
        artworkBackgroundCoordinator.update(
            using: NowPlayingContentMapper.makeBackgroundSource(for: track),
        )
    }

    func bindArtworkLoaded() {
        artworkSectionView.onArtworkLoaded = { [weak self] url, image in
            guard let self else { return }
            artworkBackgroundCoordinator.updateFromDisplayedArtwork(url: url, image: image)
            guard currentPresentation.currentTrack?.artworkURL == url else { return }
            popupItem.image = image
        }
    }

    func bindQueueActions() {
        queueSectionView.onToggleShuffle = { [weak self] in
            self?.shuffleQueueOnce()
        }
        queueSectionView.onSelectQueueTrack = { [weak self] queueIndex in
            self?.environment.playbackController.skipToQueueTrack(at: queueIndex)
        }
        queueSectionView.onRemoveQueueTrack = { [weak self] queueIndex in
            self?.environment.playbackController.removeFromQueue(at: queueIndex)
        }
        queueSectionView.onRestartCurrentTrack = { [weak self] in
            self?.environment.playbackController.restartCurrentTrack()
        }
        queueSectionView.onPlayFromHere = { [weak self] queueIndex in
            self?.environment.playbackController.skipToQueueTrack(at: queueIndex)
        }
        queueSectionView.onPlayNext = { [weak self] queueIndex in
            self?.playNext(fromQueueIndex: queueIndex)
        }
        queueSectionView.onCycleRepeatMode = { [weak self] in
            self?.environment.playbackController.cycleRepeatMode()
        }
        queueSectionView.navigationActions = { [weak self] queueIndex in
            guard let self else { return [] }
            let queue = environment.playbackController.latestSnapshot.queue
            guard queue.indices.contains(queueIndex) else { return [] }
            let track = queue[queueIndex]
            return [
                UIAction(
                    title: String(localized: "Show in Album"),
                    image: UIImage(systemName: "music.note.list"),
                ) { [weak self] _ in
                    self?.mainController?.openFromNowPlaying(.album(AlbumReference(playbackTrack: track)))
                },
                ArtistMenuProvider.goToArtist(
                    forTrackID: track.id,
                    artistName: track.artistName,
                    environment: environment,
                ) { [weak self] artist in
                    self?.mainController?.openFromNowPlaying(.artist(artist))
                },
            ]
        }
    }

    func bindContentSelector() {
        controlIslandViewModel.contentSelectorPublisher
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] selector in
                guard let self else { return }
                AppLog.info(
                    self,
                    "content selector changed selector=\(String(describing: selector)) trackID=\(currentPresentation.currentTrack?.id ?? "nil")",
                )
                handleContentSelectorChange(selector)
                refreshPlayingContent(animated: false)
            }
            .store(in: &cancellables)
    }

    func bindQueueSnapshot() {
        environment.playbackController.$snapshot
            .removeDuplicates { lhs, rhs in
                lhs.queue == rhs.queue
                    && lhs.playerIndex == rhs.playerIndex
                    && lhs.repeatMode == rhs.repeatMode
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                guard let self else { return }
                AppLog.info(
                    self,
                    "queue refresh received queueCount=\(snapshot.queue.count) historyCount=\(snapshot.history.count) upcomingCount=\(snapshot.upcoming.count) playerIndex=\(snapshot.playerIndex.map(String.init) ?? "nil") repeatMode=\(String(describing: snapshot.repeatMode))",
                )
                queueSectionView.updateQueue(
                    queue: snapshot.queue,
                    playerIndex: snapshot.playerIndex,
                    repeatMode: snapshot.repeatMode,
                )
            }
            .store(in: &cancellables)
    }

    func bindPlaybackSnapshot() {
        environment.playbackController.$snapshot
            .removeDuplicates { lhs, rhs in
                NowPlayingPresentationState(snapshot: lhs) == NowPlayingPresentationState(snapshot: rhs)
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                self?.applyPresentationSnapshot(snapshot)
            }
            .store(in: &cancellables)
    }

    func bindCleanSongTitlePreference() {
        ConfigurableKit.publisher(
            forKey: AppPreferences.cleanSongTitleKey,
            type: Bool.self,
        )
        .dropFirst()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self else { return }
            let snapshot = environment.playbackController.snapshot
            currentPresentation = NowPlayingPresentationState(snapshot: snapshot)
            AppLog.info(
                self,
                "clean-song-title preference changed queueCount=\(snapshot.queue.count) playerIndex=\(snapshot.playerIndex.map(String.init) ?? "nil")",
            )
            queueSectionView.updateQueue(
                queue: snapshot.queue,
                playerIndex: snapshot.playerIndex,
                repeatMode: snapshot.repeatMode,
            )
        }
        .store(in: &cancellables)
    }

    func bindApplicationLifecycle() {
        let notifications: [(Notification.Name, Bool)] = [
            (UIApplication.didEnterBackgroundNotification, true),
            (UIApplication.didBecomeActiveNotification, false),
        ]
        lifecycleObservers = notifications.map { name, suspended in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setInterfaceSuspended(suspended)
                }
            }
        }
        setInterfaceSuspended(UIApplication.shared.applicationState != .active)
    }

    func cancelShuffleFeedback() {
        shuffleFeedbackTask?.cancel()
        shuffleFeedbackTask = nil
        queueSectionView.setShuffleFeedbackActive(false)
    }

    func playNext(fromQueueIndex queueIndex: Int) {
        let queue = environment.playbackController.latestSnapshot.queue
        guard queue.indices.contains(queueIndex) else { return }
        let track = queue[queueIndex]
        Task {
            _ = await environment.playbackController.playNext([track])
        }
    }

    func shuffleQueueOnce() {
        guard environment.playbackController.latestSnapshot.upcoming.count > 1 else { return }
        cancelShuffleFeedback()
        queueSectionView.setShuffleFeedbackActive(true)

        Task { [weak self] in
            await self?.environment.playbackController.shuffleUpcomingQueue()
        }

        shuffleFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            shuffleFeedbackTask = nil
            queueSectionView.setShuffleFeedbackActive(false)
        }
    }
}
