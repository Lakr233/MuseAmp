//
//  MainController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import LNPopupController
import MuseAmpDatabaseKit
import Then
import UIKit

nonisolated enum RootDestination: Int, CaseIterable, Hashable {
    case albums
    case songs
    case downloads
    case playlistList
    case search
    case settings
    case artists

    var title: String {
        switch self {
        case .albums:
            String(localized: "Albums")
        case .artists:
            String(localized: "Artists")
        case .songs:
            String(localized: "Songs")
        case .downloads:
            String(localized: "Downloads")
        case .search:
            String(localized: "Search")
        case .settings:
            String(localized: "Settings")
        case .playlistList:
            String(localized: "All Playlists")
        }
    }

    var tabTitle: String {
        self == .playlistList ? String(localized: "Playlist") : title
    }

    var tabIdentifier: String {
        switch self {
        case .albums:
            "albums"
        case .artists:
            "artists"
        case .songs:
            "songs"
        case .downloads:
            "downloads"
        case .playlistList:
            "playlist"
        case .search:
            "search"
        case .settings:
            "settings"
        }
    }

    var imageName: String {
        switch self {
        case .albums:
            "square.stack"
        case .artists:
            "music.mic"
        case .songs:
            "music.note"
        case .downloads:
            "arrow.down.circle"
        case .search:
            "magnifyingglass"
        case .settings:
            "gearshape"
        case .playlistList:
            "music.note.list"
        }
    }

    @MainActor
    func makeRootViewController(environment: AppEnvironment) -> UIViewController {
        switch self {
        case .albums:
            SongLibraryViewController(environment: environment)
        case .artists:
            ArtistsViewController(environment: environment)
        case .songs:
            SongsViewController(environment: environment)
        case .downloads:
            DownloadsViewController(environment: environment)
        case .search:
            SearchViewController(environment: environment)
        case .settings:
            SettingsViewController(environment: environment)
        case .playlistList:
            PlaylistViewController(environment: environment)
        }
    }
}

nonisolated enum LayoutMode: Equatable {
    case compact
    case relaxed
    case catalyst
}

class MainController: UIViewController {
    let environment: AppEnvironment

    private(set) var currentLayoutMode: LayoutMode?
    /// What the sidebar layout shows: a playlist when set, the destination
    /// otherwise. The sidebar highlights it through syncSidebarSelection().
    var selectedDestination: RootDestination = .albums
    var selectedPlaylistID: UUID?

    // MARK: - Child Controllers

    /// Built the first time the compact layout is installed, so a relaxed or
    /// Catalyst window never builds the tab shell or its Now Playing.
    private(set) var compactTabBarControllerIfLoaded: TabBarController?
    var compactTabBarController: TabBarController {
        if let compactTabBarControllerIfLoaded {
            return compactTabBarControllerIfLoaded
        }
        let controller = TabBarController(environment: environment, nowPlayingPage: nowPlayingPage)
        controller.onOpenSettings = { [weak self] in
            self?.openSettings()
        }
        compactTabBarControllerIfLoaded = controller
        return controller
    }

    private(set) lazy var sidebarViewController = SidebarViewController(environment: environment)
    private(set) lazy var contentContainerController = UIViewController()
    private(set) lazy var rootSplitViewController = PopupBarSplitViewController(style: .doubleColumn)
    private(set) var contentNavigationControllers: [RootDestination: UINavigationController] = [:]
    private(set) var playlistNavigationControllers: [UUID: UINavigationController] = [:]

    /// From iOS 26 the sidebar layout opens Settings as a sheet instead of a
    /// sidebar page.
    static var settingsOpensAsSheet: Bool {
        if #available(iOS 26.0, *) {
            return true
        }
        return false
    }

    var popupContainerController: UIViewController {
        rootSplitViewController
    }

    #if targetEnvironment(macCatalyst)
        private(set) lazy var sidebarToggleButton = makeSidebarToggleButton()
    #endif

    /// The Now Playing page both layouts show, so a fold keeps it.
    let nowPlayingPage = NowPlayingControlIslandViewModel()

    // MARK: - Popup State (relaxed/catalyst)

    private var popupCoordinatorIfLoaded: PlaybackPopupCoordinator<NowPlayingRelaxedController>?
    private var popupCoordinator: PlaybackPopupCoordinator<NowPlayingRelaxedController> {
        if let popupCoordinatorIfLoaded {
            return popupCoordinatorIfLoaded
        }
        let coordinator = PlaybackPopupCoordinator<NowPlayingRelaxedController>(
            environment: environment,
            container: popupContainerController,
            presenter: self,
            animatesInitialPresentation: false,
            dismissesWhenOpen: true,
            isActive: { [weak self] in
                guard let self else { return false }
                return currentLayoutMode != .compact
            },
            makeContent: { [environment, nowPlayingPage] in
                NowPlayingRelaxedController(environment: environment, controlIslandViewModel: nowPlayingPage)
            },
            prepareContentForOpen: { $0.prepareForPopupOpen() },
            activeNavigationController: { [weak self] in
                self?.activeContentNavigationController
            },
            showLyrics: { [weak self] in
                self?.presentPopupLyrics()
            },
            onOpenStateChanged: { [weak self] isOpen, isFinished in
                guard let self else { return }
                setNeedsStatusBarAppearanceUpdate()
                #if targetEnvironment(macCatalyst)
                    if isOpen || isFinished {
                        updateSidebarToggleVisibility()
                    }
                #endif
            },
        )
        popupCoordinatorIfLoaded = coordinator
        return coordinator
    }

    var nowPlayingPopupContentViewController: NowPlayingRelaxedController? {
        popupCoordinatorIfLoaded?.contentViewController
    }

    var isNowPlayingPopupOpen: Bool {
        popupCoordinatorIfLoaded?.isOpen ?? false
    }

    /// Bumped on every layout transition, so a deferred reopen of Now
    /// Playing only runs for the layout that scheduled it.
    var layoutTransitionGeneration = 0
    lazy var playlistTransferCoordinator: PlaylistTransferCoordinator = {
        let coordinator = PlaylistTransferCoordinator(
            viewController: self,
            environment: environment,
        )
        coordinator.onImportCompleted = { [weak self] playlist in
            self?.showPlaylist(playlist.id)
        }
        return coordinator
    }()

    /// Imports files dropped on the window (`MenuHost+Drag`).
    private lazy var windowDrop: MenuWindowDropDelegate = {
        let host = MenuHost(environment: environment, viewController: self, place: MenuPlace(.albums))
        host.onImportPlaylistFiles = { [weak self] urls, completion in
            guard let self else {
                completion()
                return
            }
            performPlaylistImport(urls: urls, completion: completion)
        }
        return MenuWindowDropDelegate(host: host)
    }()

    lazy var serverProfileImportCoordinator = ServerProfileImportCoordinator(
        viewController: self,
        environment: environment,
    )

    /// The menu bar and keyboard commands of this window (`AppDelegate`).
    private(set) lazy var menuCommands = makeMenuCommandCenter()

    // MARK: - Init

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.clipsToBounds = true

        sidebarViewController.onItemTapped = { [weak self] item in
            self?.showSidebarItem(item)
        }
        sidebarViewController.onPlaylistsDidReload = { [weak self] playlistIDs in
            self?.cleanupStalePlaylistControllers(activeIDs: Set(playlistIDs))
        }
        environment.playbackController.presentNowPlaying = { [weak self] in
            self?.openNowPlayingAsMiniPlayerTap()
        }
        view.addInteraction(UIDropInteraction(delegate: windowDrop))
    }

    override var keyCommands: [UIKeyCommand]? {
        // The player's bare keys (Space, ⌘←, ⌘→) live here, not in the
        // menu bar, so they give way to a text field while the Controls
        // menu's items stay on.
        (super.keyCommands ?? []) + [makeSearchKeyCommand()] + menuCommands.keyCommands()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateLayoutModeIfNeeded()
        #if targetEnvironment(macCatalyst)
            updateSidebarTogglePosition()
        #endif
    }

    #if targetEnvironment(macCatalyst)
        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            updateFullScreenTitlebarRow()
            updateDetailColumnTitlebarInset()
        }
    #endif

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            contentSizeCategoryDidChange()
        }
        guard previousTraitCollection?.horizontalSizeClass != traitCollection.horizontalSizeClass else { return }
        updateLayoutModeIfNeeded()
    }

    override var childForStatusBarHidden: UIViewController? {
        if currentLayoutMode == .compact {
            return compactTabBarController
        }
        if isNowPlayingPopupOpen, let nowPlayingPopupContentViewController {
            return nowPlayingPopupContentViewController
        }
        return activeContentNavigationController
    }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        .fade
    }

    // MARK: - Mode Computation

    private func updateLayoutModeIfNeeded() {
        let mode = computeLayoutMode()
        guard mode != currentLayoutMode else { return }
        transitionToMode(mode)
    }

    private func computeLayoutMode() -> LayoutMode {
        #if targetEnvironment(macCatalyst)
            return .catalyst
        #else
            if traitCollection.horizontalSizeClass == .compact {
                return .compact
            }
            return .relaxed
        #endif
    }

    // MARK: - Mode Transition

    func transitionToMode(_ mode: LayoutMode) {
        let previousMode = currentLayoutMode
        // Read before the teardown below closes Now Playing and detaches the
        // old root, so folding or unfolding keeps both.
        let wasNowPlayingOpen = isNowPlayingOpen(in: previousMode)
        // A Settings sheet that is up stays up over the new layout.
        let carriedState = navigationState(in: previousMode)
        AppLog.info(
            "MainController+Layout",
            "transitionToMode \(String(describing: previousMode)) -> \(mode) nowPlayingOpen=\(wasNowPlayingOpen) section=\(carriedState.map { String(describing: $0.selectedSection) } ?? "nil") pages=\(carriedState?.selectedState.pages.count ?? 0)",
        )
        endSelectionOnRootLists(in: previousMode)
        currentLayoutMode = mode
        layoutTransitionGeneration &+= 1

        let isRootSwap = previousMode != nil
        switch mode {
        case .compact:
            teardownRelaxedLayout()
            compactTabBarController.restoresOpenNowPlaying = wasNowPlayingOpen
            installCompactLayout()
            if let carriedState {
                // The tab layout has no Settings tab: the last browse tab
                // stays selected and Settings, or Downloads in it, opens as
                // the sheet (LIBRARY_UI_DESIGN 2.3).
                compactTabBarController.applyNavigationState(carriedState)
                // Now Playing reopens on top; the sheet would cover it.
                if let settings = carriedState.settingsSheetState, !wasNowPlayingOpen {
                    presentSettingsSheetAfterTransition(settings, in: .compact)
                }
            }
            if isRootSwap {
                suppressSearchFieldFocusAfterRootSwap()
            }
        case .relaxed, .catalyst:
            teardownCompactLayout()
            if let carriedState {
                applySidebarNavigationState(carriedState)
            }
            if isRootSwap {
                suppressSearchFieldFocusAfterRootSwap()
            }
            if mode == .catalyst {
                installCatalystLayout()
                #if targetEnvironment(macCatalyst)
                    installSidebarToggleButton()
                #endif
            } else {
                installRelaxedLayout()
            }
            syncSidebarSelection()
        }

        if mode != .compact, previousMode == nil || previousMode == .compact {
            bindPlaybackPopup()
        } else if mode == .compact, previousMode != nil, previousMode != .compact {
            unbindPlaybackPopup()
        }

        if mode != .compact, previousMode == .compact {
            sidebarViewController.loadViewIfNeeded()
            syncSidebarSelection()
            if wasNowPlayingOpen {
                reopenNowPlayingPopupAfterLayout()
            }
        }
    }

    private func bindPlaybackPopup() {
        guard currentLayoutMode != .compact else { return }
        popupCoordinator.bind()
        popupCoordinator.prepareContent()
    }

    func unbindPlaybackPopup() {
        popupCoordinatorIfLoaded?.unbind()
    }

    private func reopenNowPlayingPopupAfterLayout() {
        let generation = layoutTransitionGeneration
        popupCoordinator.reopenAfterLayout(
            logSource: self,
            label: "reopenNowPlayingPopupAfterLayout",
            in: view,
            shouldReopen: { [weak self] in
                guard let self else { return false }
                return generation == layoutTransitionGeneration
                    && currentLayoutMode != .compact
                    && rootSplitViewController.parent === self
                    && view.window != nil
            },
        )
    }

    private func makePopupShowLyricsAction() -> UIAction {
        UIAction(
            title: String(localized: "Show Lyrics"),
            image: UIImage(systemName: "text.quote"),
        ) { [weak self] _ in
            self?.presentPopupLyrics()
        }
    }

    /// Opens Now Playing full screen in any layout, as tapping its bar
    /// does. Nothing opens with an empty queue.
    func openNowPlaying() {
        guard environment.playbackController.latestSnapshot.currentTrack != nil else { return }
        if currentLayoutMode == .compact {
            compactTabBarController.openNowPlaying()
        } else {
            popupCoordinator.prepareContent()
            popupCoordinator.present(openFullscreen: true, animated: true)
        }
    }

    private func presentPopupLyrics() {
        guard let controller = popupCoordinator.prepareContent() else { return }
        popupCoordinator.present(openFullscreen: true, animated: true)
        applyPopupLyricsSelection(on: controller)

        DispatchQueue.main.async { [weak self, weak controller] in
            guard let self, let controller else { return }
            applyPopupLyricsSelection(on: controller)
        }
    }

    private func applyPopupLyricsSelection(on controller: NowPlayingRelaxedController) {
        controller.controlIslandViewModel.setContentSelector(.lyrics)
        controller.switchRightPanel(to: .lyrics, animated: true)
    }

    private func isNowPlayingOpen(in layoutMode: LayoutMode?) -> Bool {
        switch layoutMode {
        case .compact:
            compactTabBarControllerIfLoaded?.popupPresentationState == .open
        case .relaxed, .catalyst:
            popupContainerController.popupPresentationState == .open
        case nil:
            false
        }
    }

    /// A Search screen focuses its field when it appears, which raises the
    /// keyboard. After a fold or unfold the screen appears only because its
    /// section was carried into the new root, often under a restored Now
    /// Playing, so it skips that. The sidebar layout calls this before
    /// installing its content; the tab layout can only after selecting the
    /// tab, so the screen also drops focus it already took.
    private func suppressSearchFieldFocusAfterRootSwap() {
        let navigationController: UINavigationController? = switch currentLayoutMode {
        case .compact:
            compactTabBarControllerIfLoaded?.selectedViewController as? UINavigationController
        case .relaxed, .catalyst:
            // Playlists never show Search; otherwise this is the cached
            // controller installRelaxedLayout is about to show.
            selectedPlaylistID == nil
                ? contentNavigationController(for: selectedDestination)
                : nil
        case nil:
            nil
        }
        guard let searchViewController = navigationController?.topViewController as? SearchViewController else {
            return
        }
        AppLog.info("MainController+Layout", "suppressSearchFieldFocusAfterRootSwap")
        searchViewController.suppressAutomaticFocusForLayoutSwap()
    }

    // MARK: - Destination Selection

    /// A tap on a sidebar row. Tapping the row that is already open goes
    /// back to its root list and up to its top, as tapping the selected tab
    /// does.
    func showSidebarItem(_ item: SidebarItem) {
        guard currentLayoutMode != .compact else { return }
        if isShowingSidebarItem(item), let activeContentNavigationController {
            if let searchViewController = activeContentNavigationController.viewControllers.first as? SearchViewController {
                // Back to the results, then to the top, then to the field.
                searchViewController.handleReselection(animated: true)
            } else {
                activeContentNavigationController.popToRootAndScrollToTop(animated: true)
            }
            syncSidebarSelection()
            return
        }
        switch item {
        case let .destination(destination):
            selectDestination(destination, closesNowPlaying: true)
        case let .playlist(playlistID):
            openPlaylistDetail(playlistID: playlistID, closesNowPlaying: true)
        }
    }

    func isShowingSidebarItem(_ item: SidebarItem) -> Bool {
        switch item {
        case let .destination(destination):
            selectedPlaylistID == nil
                && selectedDestination == destination
                && !(Self.settingsOpensAsSheet && destination == .settings)
        case let .playlist(playlistID):
            selectedPlaylistID == playlistID
        }
    }

    /// Shows a sidebar destination. Only a tap closes Now Playing; a page
    /// the app opens by itself, such as a fallback when the open entry
    /// goes away, leaves it open.
    func selectDestination(_ destination: RootDestination, closesNowPlaying: Bool = false) {
        guard currentLayoutMode != .compact else { return }

        if Self.settingsOpensAsSheet, destination == .settings {
            presentSettingsSheet()
            syncSidebarSelection()
            return
        }

        selectedDestination = destination
        selectedPlaylistID = nil
        presentContentNavigationController(
            contentNavigationController(for: destination),
            closesNowPlaying: closesNowPlaying,
        )
        syncSidebarSelection()
    }

    func openPlaylistDetail(playlistID: UUID, closesNowPlaying: Bool = false) {
        guard currentLayoutMode != .compact else { return }

        selectedPlaylistID = playlistID
        presentContentNavigationController(
            playlistNavigationController(for: playlistID),
            closesNowPlaying: closesNowPlaying,
        )
        syncSidebarSelection()
    }

    /// The sidebar highlights what MainController shows, whoever changed it.
    func syncSidebarSelection() {
        if let selectedPlaylistID {
            sidebarViewController.selectItem(.playlist(selectedPlaylistID))
        } else {
            sidebarViewController.selectItem(.destination(selectedDestination))
        }
    }

    private func presentContentNavigationController(
        _ navigationController: UINavigationController,
        closesNowPlaying: Bool,
    ) {
        if closesNowPlaying, popupContainerController.popupPresentationState == .open {
            popupContainerController.closePopup(animated: true)
        }

        installContentNavigationController(navigationController)

        if rootSplitViewController.displayMode == .oneOverSecondary {
            Interface.quickAnimate(duration: 0.25) {
                self.rootSplitViewController.preferredDisplayMode = .secondaryOnly
            } completion: { [weak self] _ in
                // A fold during the animation may have detached the split view.
                guard let self, rootSplitViewController.parent === self else { return }
                rootSplitViewController.preferredDisplayMode = .automatic
            }
        }
    }

    // MARK: - Playlist Navigation Controller Factory

    func playlistNavigationController(for playlistID: UUID) -> UINavigationController {
        if let existing = playlistNavigationControllers[playlistID] {
            return existing
        }

        let detailVC = PlaylistDetailViewController(playlistID: playlistID, environment: environment)
        let nav = makeContentNavigationController(root: detailVC, prefersLargeTitles: false)
        playlistNavigationControllers[playlistID] = nav
        return nav
    }

    func cleanupStalePlaylistControllers(activeIDs: Set<UUID>) {
        let staleIDs = playlistNavigationControllers.keys.filter { !activeIDs.contains($0) }
        for id in staleIDs {
            if let nav = playlistNavigationControllers.removeValue(forKey: id) {
                detachChild(nav)
            }
        }

        if let selectedPlaylistID, !activeIDs.contains(selectedPlaylistID) {
            self.selectedPlaylistID = nil
            selectDestination(.albums)
        }
    }

    // MARK: - Settings Sheet

    /// Opens Settings where the layout keeps it: a sheet in the tab layout
    /// and, from iOS 26, in the sidebar layout; the sidebar page before.
    func openSettings() {
        guard currentLayoutMode == .compact else {
            selectDestination(.settings)
            return
        }
        guard presentedViewController == nil else { return }
        presentSettingsSheet()
    }

    /// Presents Settings as a sheet, showing `state` when the other layout
    /// showed Settings or Downloads as a page.
    func presentSettingsSheet(state: SectionNavigationState? = nil, animated: Bool = true) {
        present(makeSettingsSheet(state: state), animated: animated)
    }

    func makeSettingsSheet(state: SectionNavigationState?) -> UINavigationController {
        let settingsVC = SettingsViewController(environment: environment)
        let nav = UINavigationController(rootViewController: settingsVC).then {
            $0.navigationBar.prefersLargeTitles = false
            $0.modalPresentationStyle = .formSheet
            $0.modalTransitionStyle = .coverVertical
            $0.preferredContentSize = CGSize(width: 550, height: 550)
        }
        settingsVC.navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak nav] _ in
                nav?.dismiss(animated: true)
            },
        )
        if let state {
            RouteReplay.replay(state, on: nav, environment: environment, isOnScreen: true)
        }
        return nav
    }

    // MARK: - Content Navigation Controller Factory

    func contentNavigationController(for destination: RootDestination) -> UINavigationController {
        if let existing = contentNavigationControllers[destination] {
            return existing
        }

        let rootVC = destination.makeRootViewController(environment: environment).then {
            $0.title = destination.title
        }
        let nav = makeContentNavigationController(root: rootVC, prefersLargeTitles: true)
        contentNavigationControllers[destination] = nav
        return nav
    }

    private func makeContentNavigationController(
        root: UIViewController,
        prefersLargeTitles: Bool,
    ) -> UINavigationController {
        UINavigationController(rootViewController: root).then {
            $0.navigationBar.prefersLargeTitles = prefersLargeTitles
            #if targetEnvironment(macCatalyst)
                // Keep the bar in-content; toolbar hosting would resurrect an
                // empty title bar above the full-bleed window content.
                $0.navigationBar.preferredBehavioralStyle = .pad
            #endif
        }
    }

    var activeContentNavigationController: UINavigationController? {
        if let selectedPlaylistID {
            return playlistNavigationControllers[selectedPlaylistID]
        }
        return contentNavigationControllers[selectedDestination]
    }

    // MARK: - Apple TV Content Picker

    func presentAppleTVContentPicker(receiverInfo: SyncReceiverHandshakeInfo) {
        if presentedViewController != nil {
            dismiss(animated: true) { [weak self] in
                self?.presentAppleTVContentPicker(receiverInfo: receiverInfo)
            }
            return
        }
        let environment = environment
        let picker = SyncContentPickerViewController(
            environment: environment,
            title: String(localized: "Connect to Apple TV"),
            emptySelectionMessage: String(localized: "Select at least one item to send to Apple TV."),
            checksLocalNetworkPermission: true,
        ) { tracks, picker in
            let senderVC = SyncServerStatusViewController(
                tracks: tracks,
                mode: .appleTV(receiverInfo: receiverInfo),
                environment: environment,
            )
            picker.navigationController?.pushViewController(senderVC, animated: true)
        }
        picker.presentAsFormSheet(from: self)
    }

    // MARK: - External File Import

    func performFileImport(urls: [URL]) {
        AudioImportPresenter.presentImport(
            on: self,
            importer: environment.audioFileImporter,
            urls: urls,
        ) { [weak self] in
            self?.cleanupInbox()
        }
    }

    /// The files one at a time (`PlaylistTransferCoordinator`); then
    /// `completion`.
    func performPlaylistImport(urls: [URL], completion: @escaping @MainActor () -> Void = {}) {
        guard !urls.isEmpty else {
            completion()
            return
        }
        revealPlaylistImportSurface()
        playlistTransferCoordinator.handleImportedFiles(urls, completion: completion)
    }

    func performServerProfileImport(url: URL) {
        serverProfileImportCoordinator.presentImportConfirmation(forFileURL: url)
    }

    private nonisolated func cleanupInbox() {
        let inbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Inbox", isDirectory: true)
        guard FileManager.default.fileExists(atPath: inbox.path) else { return }
        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: inbox, includingPropertiesForKeys: nil,
            )
            for file in contents {
                do {
                    try FileManager.default.removeItem(at: file)
                } catch {
                    AppLog.warning("MainController", "cleanupInbox failed to remove \(file.lastPathComponent): \(error)")
                }
            }
        } catch {
            AppLog.warning("MainController", "cleanupInbox failed: \(error)")
        }
    }

    private func revealPlaylistImportSurface() {
        switch currentLayoutMode {
        case .compact:
            compactTabBarController.selectRootDestination(.playlistList)
        case .relaxed, .catalyst, .none:
            selectDestination(.playlistList)
        }
    }

    /// Opens a playlist's page: in the Playlists tab, or the sidebar.
    func showPlaylist(_ playlistID: UUID) {
        switch currentLayoutMode {
        case .compact:
            revealPlaylistImportSurface()
            guard let navigationController = compactTabBarController.selectedViewController as? UINavigationController else {
                return
            }
            navigationController.popToRootViewController(animated: false)
            navigationController.pushViewController(
                PlaylistDetailViewController(playlistID: playlistID, environment: environment),
                animated: true,
            )
        case .relaxed, .catalyst, .none:
            openPlaylistDetail(playlistID: playlistID)
        }
    }
}
