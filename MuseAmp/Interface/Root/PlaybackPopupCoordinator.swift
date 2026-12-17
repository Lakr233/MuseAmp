//
//  PlaybackPopupCoordinator.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import ConfigurableKit
import Kingfisher
import LNPopupController
import MuseAmpDatabaseKit
import MuseAmpPlayerKit
import Then
import UIKit

private enum PopupItemUserInfoKey {
    static let trackID = "trackID"
    static let queueIndex = "queueIndex"
}

private enum PlaybackPopupConstants {
    static let placeholderArtwork: UIImage = .avatar
    static let pagingCooldown: Duration = .milliseconds(500)
}

@MainActor
final class PlaybackPopupCoordinator<Content: UIViewController>: NSObject,
    LNPopupBarDataSource,
    LNPopupBarDelegate,
    LNPopupPresentationDelegate,
    UIContextMenuInteractionDelegate
{
    private let environment: AppEnvironment
    private weak var container: UIViewController?
    private weak var presenter: UIViewController?
    private let isActive: () -> Bool
    private let makeContent: () -> Content
    private let prepareContentForOpen: (Content) -> Void
    private let activeNavigationController: () -> UINavigationController?
    private let extraLyricsActions: () -> [UIMenuElement]
    private let onOpenStateChanged: (_ isOpen: Bool, _ isFinished: Bool) -> Void
    private let animatesInitialPresentation: Bool
    private let dismissesWhenOpen: Bool

    /// Replaced in tests, which decide when a load finishes.
    var loadRemoteArtwork: (URL) async -> UIImage? = { await PlaybackPopupCoordinator.retrieveArtwork(from: $0) }

    private(set) var contentViewController: Content?
    private(set) var isOpen = false

    private var cancellables: Set<AnyCancellable> = []
    private var artworkTask: Task<Void, Never>?
    /// The artwork the bar shows or `artworkTask` is loading. Cleared when a
    /// load is cancelled or fails, so the next update loads it again instead
    /// of keeping the placeholder for the rest of the track.
    private var artworkURL: URL?
    private var pagingCooldownTask: Task<Void, Never>?
    private weak var contextMenuInteraction: UIContextMenuInteraction?

    private lazy var playPauseItem = UIBarButtonItem(
        image: UIImage(systemName: "play.fill"),
        primaryAction: UIAction { [weak self] _ in
            self?.environment.playbackController.togglePlayPause()
        },
    ).then { $0.accessibilityIdentifier = "popup.playPause" }

    private lazy var nextItem = UIBarButtonItem(
        image: UIImage(systemName: "forward.fill"),
        primaryAction: UIAction { [weak self] _ in
            self?.environment.playbackController.next()
        },
    ).then { $0.accessibilityIdentifier = "popup.next" }

    private lazy var playbackMenuProvider = PlaybackMenuProvider(
        playbackController: environment.playbackController,
    )
    private var songContextMenuProvider: SongContextMenuProvider?

    init(
        environment: AppEnvironment,
        container: UIViewController,
        presenter: UIViewController,
        animatesInitialPresentation: Bool = true,
        dismissesWhenOpen: Bool = false,
        isActive: @escaping () -> Bool,
        makeContent: @escaping () -> Content,
        prepareContentForOpen: @escaping (Content) -> Void,
        activeNavigationController: @escaping () -> UINavigationController?,
        extraLyricsActions: @escaping () -> [UIMenuElement] = { [] },
        onOpenStateChanged: @escaping (_ isOpen: Bool, _ isFinished: Bool) -> Void,
    ) {
        self.environment = environment
        self.container = container
        self.presenter = presenter
        self.animatesInitialPresentation = animatesInitialPresentation
        self.dismissesWhenOpen = dismissesWhenOpen
        self.isActive = isActive
        self.makeContent = makeContent
        self.prepareContentForOpen = prepareContentForOpen
        self.activeNavigationController = activeNavigationController
        self.extraLyricsActions = extraLyricsActions
        self.onOpenStateChanged = onOpenStateChanged
        super.init()
    }

    deinit {
        artworkTask?.cancel()
        pagingCooldownTask?.cancel()
    }

    // MARK: - Lifecycle

    func bind() {
        configurePopupBar()
        cancellables.removeAll()

        ConfigurableKit.publisher(
            forKey: AppPreferences.cleanSongTitleKey,
            type: Bool.self,
        )
        .dropFirst()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            guard let self else { return }
            updateItem(using: environment.playbackController.snapshot)
        }
        .store(in: &cancellables)

        environment.playbackController.$snapshot
            .removeDuplicates { lhs, rhs in
                lhs.currentTrack == rhs.currentTrack
                    && lhs.state == rhs.state
                    && lhs.upcoming == rhs.upcoming
                    && lhs.repeatMode == rhs.repeatMode
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                self?.syncPresentation(with: snapshot)
            }
            .store(in: &cancellables)

        environment.playbackController.$snapshot
            .removeDuplicates { lhs, rhs in
                lhs.currentTime == rhs.currentTime
                    && lhs.duration == rhs.duration
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                self?.updateProgress(using: snapshot)
            }
            .store(in: &cancellables)

        environment.playbackController.playbackTimeSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] currentTime, duration in
                guard let self else { return }
                let snapshot = environment.playbackController.latestSnapshot
                    .withTime(currentTime, duration: duration)
                updateProgress(using: snapshot)
            }
            .store(in: &cancellables)
    }

    func unbind() {
        cancellables.removeAll()
        cancelTransientTasks()
        if let container, container.popupPresentationState != .barHidden {
            container.dismissPopupBar(animated: false)
        }
        // Dismissing does not report a close, so reset explicitly.
        isOpen = false
    }

    func releaseContent() {
        cancelTransientTasks()
        contentViewController = nil
        isOpen = false
    }

    @discardableResult
    func prepareContent() -> Content? {
        guard let controller = makeContentIfNeeded() else { return nil }
        controller.loadViewIfNeeded()
        updateItem(using: environment.playbackController.snapshot)
        return controller
    }

    // MARK: - Presentation

    func syncPresentation(with snapshot: PlaybackSnapshot) {
        guard isActive(), let container else { return }

        guard snapshot.currentTrack != nil else {
            pagingCooldownTask?.cancel()
            pagingCooldownTask = nil
            if !dismissesWhenOpen {
                updateItem(using: snapshot)
            }
            let state = container.popupPresentationState
            let shouldDismiss = dismissesWhenOpen ? state != .barHidden : state == .barPresented
            if shouldDismiss {
                container.dismissPopupBar(animated: true)
            }
            return
        }

        guard pagingCooldownTask == nil else {
            updateProgress(using: snapshot)
            return
        }

        updateItem(using: snapshot)

        let animated = animatesInitialPresentation || container.popupPresentationState != .barHidden
        present(openFullscreen: false, animated: animated)
    }

    func present(openFullscreen: Bool, animated: Bool) {
        guard let container, let controller = makeContentIfNeeded() else { return }
        updateItem(using: environment.playbackController.snapshot)

        if container.popupPresentationState == .barHidden || container.popupContent !== controller {
            container.presentPopupBar(with: controller, openPopup: openFullscreen, animated: animated)
            return
        }

        guard openFullscreen, container.popupPresentationState != .open else { return }
        container.openPopup(animated: animated)
    }

    /// Opens Now Playing without animation once the container has been laid out
    /// at its new size: LNPopupController can drop an open requested beforehand.
    func reopenAfterLayout(
        logSource: AnyObject,
        label: String,
        in view: UIView,
        shouldReopen: @escaping () -> Bool,
        syncIfEmpty: Bool = false,
    ) {
        DispatchQueue.main.async { [weak self, weak logSource, weak view] in
            guard let self, let view, shouldReopen() else {
                if let logSource {
                    AppLog.info(logSource, "\(label) skipped, layout changed")
                }
                return
            }
            let snapshot = environment.playbackController.snapshot
            guard snapshot.currentTrack != nil else {
                if let logSource {
                    AppLog.info(logSource, "\(label) skipped, nothing playing")
                }
                if syncIfEmpty {
                    syncPresentation(with: snapshot)
                }
                return
            }
            view.layoutIfNeeded()
            // Nothing may keep the keyboard up over the restored Now Playing.
            view.window?.endEditing(true)
            if let logSource {
                AppLog.info(logSource, label)
            }
            present(openFullscreen: true, animated: false)
        }
    }

    // MARK: - Popup Item Updates

    func updateItem(using snapshot: PlaybackSnapshot) {
        guard isActive(), let container else { return }
        _ = makeContentIfNeeded()

        let bar = container.popupBar
        let popupItem = bar.popupItem ?? LNPopupItem().then { bar.popupItem = $0 }
        popupItem.barButtonItems = [playPauseItem, nextItem]

        if let currentTrack = snapshot.currentTrack {
            let sanitizedTitle = currentTrack.title.sanitizedTrackTitle
            if popupItem.title != sanitizedTitle {
                popupItem.title = sanitizedTitle
            }
            if popupItem.subtitle != currentTrack.artistName {
                popupItem.subtitle = currentTrack.artistName
            }
            playPauseItem.image = UIImage(systemName: snapshot.state == .playing ? "pause.fill" : "play.fill")
            playPauseItem.isEnabled = true
            nextItem.isEnabled = NowPlayingContentMapper.isNextAvailable(for: snapshot)
            popupItem.accessibilityProgressLabel = String(localized: "Playback Progress")
            applyProgress(from: snapshot, to: popupItem)
            popupItem.userInfo = [
                PopupItemUserInfoKey.trackID: currentTrack.id,
                PopupItemUserInfoKey.queueIndex: snapshot.playerIndex as Any,
            ]
            updateArtwork(for: currentTrack.artworkURL, popupItem: popupItem)
        } else {
            popupItem.title = String(localized: "Nothing Playing")
            popupItem.subtitle = nil
            playPauseItem.image = UIImage(systemName: "play.fill")
            playPauseItem.isEnabled = false
            nextItem.isEnabled = false
            popupItem.progress = 0
            popupItem.accessibilityProgressValue = nil
            popupItem.userInfo = nil
            updateArtwork(for: nil, popupItem: popupItem)
        }
    }

    // MARK: - LNPopupBarDataSource

    func popupBar(_: LNPopupBar, popupItemBefore popupItem: LNPopupItem) -> LNPopupItem? {
        adjacentPopupItem(from: popupItem, offset: -1)
    }

    func popupBar(_: LNPopupBar, popupItemAfter popupItem: LNPopupItem) -> LNPopupItem? {
        adjacentPopupItem(from: popupItem, offset: 1)
    }

    // MARK: - LNPopupBarDelegate

    func popupBar(
        _: LNPopupBar,
        didDisplay newPopupItem: LNPopupItem,
        previous previousPopupItem: LNPopupItem?,
    ) {
        guard let previousPopupItem,
              let newIndex = newPopupItem.userInfo?[PopupItemUserInfoKey.queueIndex] as? Int,
              let previousIndex = previousPopupItem.userInfo?[PopupItemUserInfoKey.queueIndex] as? Int,
              newIndex != previousIndex
        else { return }

        pagingCooldownTask?.cancel()
        pagingCooldownTask = Task { [weak self] in
            do {
                try await Task.sleep(for: PlaybackPopupConstants.pagingCooldown)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            pagingCooldownTask = nil
            syncPresentation(with: environment.playbackController.snapshot)
        }
        environment.playbackController.skipToQueueTrack(at: newIndex)
    }

    // MARK: - LNPopupPresentationDelegate

    func popupPresentationController(
        _: UIViewController,
        willOpenPopupWithContentController _: UIViewController,
        animated _: Bool,
    ) {
        isOpen = true
        if let contentViewController {
            prepareContentForOpen(contentViewController)
        }
        onOpenStateChanged(true, false)
    }

    func popupPresentationController(
        _: UIViewController,
        willClosePopupWithContentController _: UIViewController,
        animated _: Bool,
    ) {
        isOpen = false
        onOpenStateChanged(false, false)
    }

    func popupPresentationController(
        _: UIViewController,
        didClosePopupWithContentController _: UIViewController,
        animated _: Bool,
    ) {
        isOpen = false
        onOpenStateChanged(false, true)

        if environment.playbackController.snapshot.currentTrack == nil {
            container?.dismissPopupBar(animated: true)
        }
    }

    // MARK: - UIContextMenuInteractionDelegate

    func contextMenuInteraction(
        _: UIContextMenuInteraction,
        configurationForMenuAtLocation _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let track = environment.playbackController.snapshot.currentTrack else {
            return nil
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.buildContextMenu(for: track)
        }
    }

    // MARK: - Private Helpers

    private func configurePopupBar() {
        guard let container else { return }
        let bar = container.popupBar
        bar.customBarViewController = nil
        bar.barStyle = .floating
        bar.progressViewStyle = .bottom
        bar.usesContentControllersAsDataSource = false
        bar.dataSource = self
        bar.delegate = self

        if contextMenuInteraction?.view !== bar {
            let interaction = UIContextMenuInteraction(delegate: self)
            bar.addInteraction(interaction)
            contextMenuInteraction = interaction
        }

        container.popupInteractionStyle = .drag
        container.popupPresentationDelegate = self
    }

    private func cancelTransientTasks() {
        if let artworkTask {
            artworkTask.cancel()
            artworkURL = nil
        }
        artworkTask = nil
        pagingCooldownTask?.cancel()
        pagingCooldownTask = nil
    }

    private func makeContentIfNeeded() -> Content? {
        if let contentViewController {
            return contentViewController
        }
        guard isActive() else { return nil }
        let controller = makeContent()
        controller.title = String(localized: "Now Playing")
        contentViewController = controller
        return controller
    }

    private func updateProgress(using snapshot: PlaybackSnapshot) {
        guard isActive(),
              let popupItem = container?.popupBar.popupItem,
              snapshot.currentTrack != nil
        else { return }
        applyProgress(from: snapshot, to: popupItem)
    }

    private func applyProgress(from snapshot: PlaybackSnapshot, to popupItem: LNPopupItem) {
        let progress = snapshot.duration > 0 ? min(max(snapshot.currentTime / snapshot.duration, 0), 1) : 0
        popupItem.progress = Float(progress)
        popupItem.accessibilityProgressValue = "\(formattedPlaybackTime(snapshot.currentTime)) / \(formattedPlaybackTime(snapshot.duration))"
    }

    private func updateArtwork(for artworkURL: URL?, popupItem: LNPopupItem) {
        if artworkURL == self.artworkURL, popupItem.image != nil || artworkTask != nil {
            return
        }

        artworkTask?.cancel()
        artworkTask = nil
        self.artworkURL = artworkURL

        guard let artworkURL else {
            popupItem.image = PlaybackPopupConstants.placeholderArtwork
            return
        }

        if artworkURL.isFileURL {
            let image = UIImage(contentsOfFile: artworkURL.path)
            if image == nil {
                AppLog.warning(self, "updatePopupArtwork missing local artwork path=\(artworkURL.path)")
            }
            popupItem.image = image ?? PlaybackPopupConstants.placeholderArtwork
            return
        }

        popupItem.image = PlaybackPopupConstants.placeholderArtwork

        artworkTask = Task { [weak self, weak popupItem] in
            guard let self else { return }
            let image = await loadRemoteArtwork(artworkURL)
            guard !Task.isCancelled, self.artworkURL == artworkURL else { return }
            artworkTask = nil
            guard let image else {
                self.artworkURL = nil
                return
            }
            popupItem?.image = image
        }
    }

    private static func retrieveArtwork(from artworkURL: URL) async -> UIImage? {
        do {
            return try await KingfisherManager.shared.retrieveImage(
                with: ArtworkImageSource.source(for: artworkURL),
                options: ArtworkImageSource.options(for: artworkURL),
            ).image
        } catch {
            if !Task.isCancelled {
                AppLog.warning("PlaybackPopupCoordinator", "retrievePopupArtwork failed url=\(artworkURL.redactedLogDescription) error=\(error.localizedDescription)")
            }
            return nil
        }
    }

    private func adjacentPopupItem(from popupItem: LNPopupItem, offset: Int) -> LNPopupItem? {
        guard let queueIndex = popupItem.userInfo?[PopupItemUserInfoKey.queueIndex] as? Int else {
            return nil
        }
        let targetIndex = queueIndex + offset
        let queue = environment.playbackController.snapshot.queue
        guard queue.indices.contains(targetIndex) else { return nil }

        let track = queue[targetIndex]
        let item = LNPopupItem()
        item.title = track.title.sanitizedTrackTitle
        item.subtitle = track.artistName
        item.image = PlaybackPopupConstants.placeholderArtwork
        item.progress = 0
        item.userInfo = [
            PopupItemUserInfoKey.trackID: track.id,
            PopupItemUserInfoKey.queueIndex: targetIndex,
        ]

        if let artworkURL = track.artworkURL {
            if artworkURL.isFileURL {
                item.image = UIImage(contentsOfFile: artworkURL.path) ?? PlaybackPopupConstants.placeholderArtwork
            } else {
                Task { [weak self, weak item] in
                    guard let self, let image = await loadRemoteArtwork(artworkURL) else { return }
                    item?.image = image
                }
            }
        }

        return item
    }

    private func resolveSongContextMenuProvider(presenter: UIViewController) -> SongContextMenuProvider {
        if let songContextMenuProvider {
            return songContextMenuProvider
        }
        let provider = SongContextMenuProvider(
            playlistMenuProvider: AddToPlaylistMenuProvider(
                playlistStore: environment.playlistStore,
                viewController: presenter,
            ),
            lyricsReloadService: environment.lyricsReloadService,
            viewController: presenter,
        )
        songContextMenuProvider = provider
        return provider
    }

    private func buildContextMenu(for track: PlaybackTrack) -> UIMenu? {
        guard let presenter else { return nil }
        let snapshot = environment.playbackController.snapshot
        let repairAction = LibraryUI.repairArtworkAction(
            forTrackID: track.id,
            on: presenter,
            environment: environment,
        )

        return resolveSongContextMenuProvider(presenter: presenter).menu(
            title: track.title.sanitizedTrackTitle,
            for: track.playlistEntry,
            configuration: .init(
                availablePlaylists: { [weak self] in
                    self?.environment.playlistStore.playlists ?? []
                },
                showInAlbum: { [weak self] in
                    guard let self, let navigationController = activeNavigationController() else { return }
                    LibraryNavigator.open(
                        .album(AlbumReference(playbackTrack: track)),
                        in: navigationController,
                        environment: environment,
                    )
                },
                goToArtist: ArtistMenuProvider.goToArtist(
                    forTrackID: track.id,
                    artistName: track.artistName,
                    environment: environment,
                ) { [weak self] artist in
                    guard let self, let navigationController = activeNavigationController() else { return }
                    LibraryNavigator.open(.artist(artist), in: navigationController, environment: environment)
                },
                primaryActions: playbackMenuProvider.songPrimaryActions(
                    trackProvider: { [weak self] in
                        self?.environment.playbackController.snapshot.currentTrack
                    },
                    queueProvider: { [weak self] in
                        self?.environment.playbackController.snapshot.queue ?? []
                    },
                    sourceProvider: { snapshot.source ?? .library },
                ),
                lyricsActionsBeforeReload: extraLyricsActions(),
                secondaryActions: repairAction.map { [$0] } ?? [],
            ),
        )
    }
}
