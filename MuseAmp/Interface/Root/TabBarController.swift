//
//  TabBarController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import LNPopupController
import Then
import UIKit

class TabBarController: UITabBarController {
    private enum Accessibility {
        static let tabBar = "main.tabbar"
    }

    /// Search comes after these, last on every system version, where the
    /// system puts the search tab too. Settings has no tab: a gear on these
    /// roots opens it as a sheet.
    static let leadingDestinations: [RootDestination] = [.albums, .artists, .songs, .playlistList]

    let environment: AppEnvironment
    private let nowPlayingPage: NowPlayingControlIslandViewModel
    private var cancellables: Set<AnyCancellable> = []
    /// The navigation controller of every tab built so far. From iOS 18 a
    /// tab builds its controllers the first time it is needed, so a section
    /// missing here has never been shown.
    private(set) var tabNavigationControllers: [RootDestination: UINavigationController] = [:]

    /// Opens Settings; the root presents it as a sheet.
    var onOpenSettings: (() -> Void)?
    /// The Settings gear of every root built so far, by section.
    private(set) var settingsButtons: [RootDestination: UIBarButtonItem] = [:]
    private var activeDownloadCount = 0

    /// Set by the root before it attaches this shell in place of a layout
    /// whose Now Playing was open, so the next attach opens it again.
    var restoresOpenNowPlaying = false
    /// Bumped on every detach, so a deferred reopen of Now
    /// Playing only runs while the attachment that scheduled it lasts.
    private var attachmentGeneration = 0

    private lazy var popupCoordinator = PlaybackPopupCoordinator<NowPlayingCompactController>(
        environment: environment,
        container: self,
        presenter: self,
        isActive: { [weak self] in
            self?.parent != nil
        },
        makeContent: { [environment, nowPlayingPage] in
            NowPlayingCompactController(environment: environment, controlIslandViewModel: nowPlayingPage)
        },
        prepareContentForOpen: { $0.prepareForPopupOpen() },
        activeNavigationController: { [weak self] in
            self?.selectedViewController as? UINavigationController
        },
        onOpenStateChanged: { [weak self] _, _ in
            self?.setNeedsStatusBarAppearanceUpdate()
        },
    )

    var nowPlayingPopupContentViewController: NowPlayingCompactController? {
        popupCoordinator.contentViewController
    }

    init(
        environment: AppEnvironment,
        nowPlayingPage: NowPlayingControlIslandViewModel = NowPlayingControlIslandViewModel(),
    ) {
        self.environment = environment
        self.nowPlayingPage = nowPlayingPage
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tabBar.accessibilityIdentifier = Accessibility.tabBar
        delegate = self

        if #available(iOS 18.0, *) {
            setupWithUITab()
        } else {
            setupWithViewControllers()
        }

        popupCoordinator.bind()
        bindDownloadsBadge()
    }

    override func willMove(toParent parent: UIViewController?) {
        // Dismiss while the bar is still in the window: LNPopupController
        // defers a dismissal requested off-window until the view returns,
        // and keeps the content controller alive until then.
        if parent == nil, popupPresentationState != .barHidden {
            dismissPopupBar(animated: false)
        }
        super.willMove(toParent: parent)
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        guard parent != nil else {
            // Only a detach cancels a pending reopen: UIKit can report the
            // same attach more than once.
            attachmentGeneration &+= 1
            popupCoordinator.releaseContent()
            restoresOpenNowPlaying = false
            return
        }
        prepareNowPlayingPopupContentViewController()
        guard restoresOpenNowPlaying else {
            popupCoordinator.syncPresentation(with: environment.playbackController.snapshot)
            return
        }
        restoresOpenNowPlaying = false
        let generation = attachmentGeneration
        popupCoordinator.reopenAfterLayout(
            logSource: self,
            label: "reopenNowPlayingAfterAttach",
            in: view,
            shouldReopen: { [weak self] in
                guard let self else { return false }
                return generation == attachmentGeneration && self.parent != nil
            },
            syncIfEmpty: true,
        )
    }

    override var childForStatusBarHidden: UIViewController? {
        if popupCoordinator.isOpen, let nowPlayingPopupContentViewController {
            return nowPlayingPopupContentViewController
        }
        return selectedViewController
    }

    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
        .fade
    }

    func prepareNowPlayingPopupContentViewController() {
        popupCoordinator.prepareContent()
    }

    func updateNowPlayingPopupItem(using snapshot: PlaybackSnapshot) {
        popupCoordinator.updateItem(using: snapshot)
    }

    /// Opens Now Playing full screen, as tapping its bar does.
    func openNowPlaying() {
        popupCoordinator.prepareContent()
        popupCoordinator.present(openFullscreen: true, animated: true)
    }

    // MARK: - Tab Setup

    private static func makeTabNavigationController(
        for destination: RootDestination,
        environment: AppEnvironment,
    ) -> UINavigationController {
        let viewController = destination.makeRootViewController(environment: environment)
        viewController.title = destination.tabTitle
        return UINavigationController(rootViewController: viewController).then {
            $0.navigationBar.prefersLargeTitles = true
            $0.navigationBar.accessibilityIdentifier = "nav.\(destination.tabIdentifier)"
        }
    }

    private func makeTrackedTabNavigationController(for destination: RootDestination) -> UINavigationController {
        let navigationController = Self.makeTabNavigationController(for: destination, environment: environment)
        tabNavigationControllers[destination] = navigationController
        if let root = navigationController.viewControllers.first as? LibraryListViewController {
            root.leadingRootItem = makeSettingsButton(for: destination)
        }
        return navigationController
    }

    /// The Search root has none: its bar belongs to the search field.
    private func makeSettingsButton(for destination: RootDestination) -> UIBarButtonItem {
        let item = SettingsBarButton.make { [weak self] in
            self?.onOpenSettings?()
        }
        SettingsBarButton.showDownloads(count: activeDownloadCount, on: item)
        settingsButtons[destination] = item
        return item
    }

    @available(iOS 18.0, *)
    private func makeUITab(for destination: RootDestination) -> UITab {
        let tab = UITab(
            title: destination.tabTitle,
            image: UIImage(systemName: destination.imageName),
            identifier: destination.tabIdentifier,
        ) { [weak self] _ in
            guard let self else { return UIViewController() }
            return makeTrackedTabNavigationController(for: destination)
        }
        tab.isSpringLoaded = destination.springLoadsTab
        return tab
    }

    @available(iOS 18.0, *)
    private func makeSearchTab() -> UISearchTab {
        UISearchTab { [weak self] _ in
            guard let self else { return UIViewController() }
            return makeTrackedTabNavigationController(for: .search)
        }
    }

    private func makeLegacyTabNavigationController(for destination: RootDestination) -> UINavigationController {
        makeTrackedTabNavigationController(for: destination).then {
            $0.tabBarItem = UITabBarItem(
                title: destination.tabTitle,
                image: UIImage(systemName: destination.imageName),
                selectedImage: nil,
            )
            $0.tabBarItem.accessibilityIdentifier = "tab.\(destination.tabIdentifier)"
            $0.tabBarItem.isSpringLoaded = destination.springLoadsTab
        }
    }

    @available(iOS 18.0, *)
    private func setupWithUITab() {
        tabs = Self.leadingDestinations.map(makeUITab(for:)) + [makeSearchTab()]
    }

    private func setupWithViewControllers() {
        viewControllers = (Self.leadingDestinations + [.search]).map(makeLegacyTabNavigationController(for:))
    }

    // MARK: - Root Destination

    /// The root destination of the selected tab, so a layout swap can show
    /// the same section in the sidebar.
    var selectedRootDestination: RootDestination? {
        selectedViewController.flatMap(Self.rootDestination(of:))
    }

    /// Selects the tab for a sidebar destination. Settings and Downloads,
    /// which open as a sheet here, keep the current selection.
    func selectRootDestination(_ destination: RootDestination) {
        if #available(iOS 18.0, *) {
            guard let tab = tab(for: destination), selectedTab !== tab else { return }
            selectedTab = tab
            return
        }

        guard let index = viewControllers?.firstIndex(where: { Self.rootDestination(of: $0) == destination }),
              selectedIndex != index
        else { return }
        selectedIndex = index
    }

    @available(iOS 18.0, *)
    func tab(for destination: RootDestination) -> UITab? {
        tabs.first { candidate in
            switch destination {
            case .albums, .artists, .songs, .playlistList:
                candidate.identifier == destination.tabIdentifier
            case .search:
                candidate is UISearchTab
            case .downloads, .settings:
                false
            }
        }
    }

    private static func rootDestination(of tabViewController: UIViewController) -> RootDestination? {
        guard let navigationController = tabViewController as? UINavigationController,
              let rootViewController = navigationController.viewControllers.first
        else { return nil }
        switch rootViewController {
        case is SongLibraryViewController:
            return .albums
        case is SongsViewController:
            return .songs
        case is ArtistsViewController:
            return .artists
        case is PlaylistViewController:
            return .playlistList
        case is SearchViewController:
            return .search
        default:
            return nil
        }
    }

    private func bindDownloadsBadge() {
        environment.downloadManager.tasksPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tasks in
                self?.showActiveDownloads(count: tasks.count)
            }
            .store(in: &cancellables)
    }

    func showActiveDownloads(count: Int) {
        activeDownloadCount = count
        for item in settingsButtons.values {
            SettingsBarButton.showDownloads(count: count, on: item)
        }
    }
}

extension RootDestination {
    /// Hovering a drag over the Playlists tab opens it, so songs can be
    /// dropped on a playlist (plan §7.2).
    var springLoadsTab: Bool {
        self == .playlistList
    }
}
