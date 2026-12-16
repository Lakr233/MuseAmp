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

    private static let leadingDestinations: [RootDestination] = [.albums, .songs, .playlistList]

    let environment: AppEnvironment
    private let nowPlayingPage: NowPlayingControlIslandViewModel
    private var cancellables: Set<AnyCancellable> = []
    /// The navigation controller of every tab built so far. From iOS 18 a
    /// tab builds its controllers the first time it is needed, so a section
    /// missing here has never been shown.
    private(set) var tabNavigationControllers: [RootDestination: UINavigationController] = [:]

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
        observeServerConfigurationChanges()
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

    // MARK: - Tab Setup

    private static func makeTabNavigationController(
        for destination: RootDestination,
        environment: AppEnvironment,
        prefersLargeTitles: Bool,
    ) -> UINavigationController {
        let viewController = destination.makeRootViewController(environment: environment)
        viewController.title = destination.tabTitle
        return UINavigationController(rootViewController: viewController).then {
            $0.navigationBar.prefersLargeTitles = prefersLargeTitles
            $0.navigationBar.accessibilityIdentifier = "nav.\(destination.tabIdentifier)"
        }
    }

    private func makeTrackedTabNavigationController(
        for destination: RootDestination,
        prefersLargeTitles: Bool,
    ) -> UINavigationController {
        let navigationController = Self.makeTabNavigationController(
            for: destination,
            environment: environment,
            prefersLargeTitles: prefersLargeTitles,
        )
        tabNavigationControllers[destination] = navigationController
        return navigationController
    }

    @available(iOS 18.0, *)
    private func makeUITab(for destination: RootDestination) -> UITab {
        UITab(
            title: destination.tabTitle,
            image: UIImage(systemName: destination.imageName),
            identifier: destination.tabIdentifier,
        ) { [weak self] _ in
            guard let self else { return UIViewController() }
            return makeTrackedTabNavigationController(for: destination, prefersLargeTitles: true)
        }
    }

    @available(iOS 18.0, *)
    private func makeSearchTab() -> UISearchTab {
        UISearchTab { [weak self] _ in
            guard let self else { return UIViewController() }
            return makeTrackedTabNavigationController(for: .search, prefersLargeTitles: false)
        }
    }

    private func makeLegacyTabNavigationController(for destination: RootDestination) -> UINavigationController {
        makeTrackedTabNavigationController(for: destination, prefersLargeTitles: true).then {
            $0.tabBarItem = UITabBarItem(
                title: destination.tabTitle,
                image: UIImage(systemName: destination.imageName),
                selectedImage: nil,
            )
            $0.tabBarItem.accessibilityIdentifier = "tab.\(destination.tabIdentifier)"
        }
    }

    @available(iOS 18.0, *)
    private func setupWithUITab() {
        var built = Self.leadingDestinations.map(makeUITab(for:))
        let settingsTab = makeUITab(for: .settings)
        let searchTab = AppPreferences.currentSubsonicConfiguration != nil ? makeSearchTab() : nil

        if #available(iOS 26.0, *) {
            built.append(settingsTab)
            if let searchTab {
                built.append(searchTab)
            }
        } else {
            if let searchTab {
                built.append(searchTab)
            }
            built.append(settingsTab)
        }
        tabs = built
    }

    private func setupWithViewControllers() {
        var destinations = Self.leadingDestinations
        if AppPreferences.currentSubsonicConfiguration != nil {
            destinations.append(.search)
        }
        destinations.append(.settings)
        viewControllers = destinations.map(makeLegacyTabNavigationController(for:))
    }

    // MARK: - Root Destination

    /// The root destination of the selected tab, so a layout swap can show
    /// the same section in the sidebar.
    var selectedRootDestination: RootDestination? {
        selectedViewController.flatMap(Self.rootDestination(of:))
    }

    /// Selects the tab for a sidebar destination. Destinations without a
    /// tab keep the current selection.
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
            case .albums, .songs, .playlistList, .settings:
                candidate.identifier == destination.tabIdentifier
            case .search:
                candidate is UISearchTab
            case .downloads:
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
        case is PlaylistViewController:
            return .playlistList
        case is SearchViewController:
            return .search
        case is SettingsViewController:
            return .settings
        default:
            return nil
        }
    }

    private func bindDownloadsBadge() {
        environment.downloadManager.tasksPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tasks in
                self?.updateDownloadsBadge(count: tasks.count)
            }
            .store(in: &cancellables)
    }

    private func updateDownloadsBadge(count: Int) {
        let badgeValue = count > 0 ? String(count) : nil
        if #available(iOS 18.0, *) {
            tabs.first { $0.identifier == RootDestination.settings.tabIdentifier }?.badgeValue = badgeValue
            return
        }
        viewControllers?.first { Self.rootDestination(of: $0) == .settings }?.tabBarItem.badgeValue = badgeValue
    }

    // MARK: - Server Configuration

    private func observeServerConfigurationChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleServerConfigurationDidChange),
            name: .serverConfigurationDidChange,
            object: nil,
        )
    }

    @objc private func handleServerConfigurationDidChange() {
        let shouldShow = AppPreferences.currentSubsonicConfiguration != nil

        if #available(iOS 18.0, *) {
            let currentTabs = tabs
            guard shouldShow != currentTabs.contains(where: { $0 is UISearchTab }) else { return }
            guard shouldShow else {
                tabs = currentTabs.filter { !($0 is UISearchTab) }
                tabNavigationControllers[.search] = nil
                return
            }
            let searchTab = makeSearchTab()
            if #available(iOS 26.0, *) {
                tabs = currentTabs + [searchTab]
            } else if let settingsIndex = currentTabs.firstIndex(where: { $0.identifier == RootDestination.settings.tabIdentifier }) {
                var updated = currentTabs
                updated.insert(searchTab, at: settingsIndex)
                tabs = updated
            }
            return
        }

        let currentVCs = viewControllers ?? []
        guard shouldShow != currentVCs.contains(where: { Self.rootDestination(of: $0) == .search }) else { return }
        guard shouldShow else {
            viewControllers = currentVCs.filter { Self.rootDestination(of: $0) != .search }
            tabNavigationControllers[.search] = nil
            return
        }
        guard let settingsIndex = currentVCs.firstIndex(where: { Self.rootDestination(of: $0) == .settings }) else {
            return
        }
        var updated = currentVCs
        updated.insert(makeLegacyTabNavigationController(for: .search), at: settingsIndex)
        viewControllers = updated
    }
}
