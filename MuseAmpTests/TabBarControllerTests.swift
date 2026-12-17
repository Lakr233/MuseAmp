import LNPopupController
@testable import MuseAmp
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct TabBarControllerTests {
    @Test
    func `Reselecting a root tab scrolls its primary scroll view to top`() {
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()

        let root = ScrollHostViewController()
        let navigationController = UINavigationController(rootViewController: root)
        navigationController.loadViewIfNeeded()
        root.loadViewIfNeeded()
        root.scrollView.contentInset.top = 28
        root.scrollView.contentOffset = CGPoint(x: 0, y: 180)

        tabBar.setViewControllers([navigationController], animated: false)
        tabBar.selectedViewController = navigationController

        tabBar.handleReselection(of: navigationController, animated: false)

        #expect(root.scrollView.contentOffset.y == -root.scrollView.adjustedContentInset.top)
    }

    @Test
    func `The selected tab is not selected again`() throws {
        guard #available(iOS 18.0, *) else { return }
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()
        let selected = try #require(tabBar.selectedTab ?? tabBar.tabs.first)
        tabBar.selectedTab = selected
        let other = try #require(tabBar.tabs.last)

        #expect(!tabBar.tabBarController(tabBar, shouldSelectTab: selected))
        #expect(tabBar.tabBarController(tabBar, shouldSelectTab: other))
    }

    @Test
    func `Reselecting a nested tab pops to root then scrolls to top`() {
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()

        let root = ScrollHostViewController()
        let detail = UIViewController()
        let navigationController = UINavigationController(rootViewController: root)
        navigationController.loadViewIfNeeded()
        root.loadViewIfNeeded()
        detail.loadViewIfNeeded()
        root.scrollView.contentInset.top = 20
        root.scrollView.contentOffset = CGPoint(x: 0, y: 220)
        navigationController.pushViewController(detail, animated: false)

        tabBar.setViewControllers([navigationController], animated: false)
        tabBar.selectedViewController = navigationController

        tabBar.handleReselection(of: navigationController, animated: false)

        #expect(navigationController.topViewController === root)
        #expect(root.scrollView.contentOffset.y == -root.scrollView.adjustedContentInset.top)
        #expect(navigationController.viewControllers.count == 1)
    }

    @Test
    func `Tab bar has correct accessibility identifiers`() throws {
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()

        #expect(tabBar.tabBar.accessibilityIdentifier == "main.tabbar")

        if #available(iOS 18.0, *) {
            #expect(tabBar.tabs.dropLast().map(\.identifier) == ["albums", "artists", "songs", "playlist"])
            #expect(tabBar.tabs.last is UISearchTab)
            return
        }

        let vcs = try #require(tabBar.viewControllers)
        let tabIDs = vcs.map(\.tabBarItem.accessibilityIdentifier)
        #expect(tabIDs == ["tab.albums", "tab.artists", "tab.songs", "tab.playlist", "tab.search"])
    }

    @Test
    func `Each tab wraps its root in UINavigationController with large titles`() throws {
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()

        if #available(iOS 18.0, *) {
            let selectedControllers = materializedControllers(from: tabBar)
            #expect(selectedControllers.count == 5)

            let navControllers = try selectedControllers.map { controller in
                try #require(controller as? UINavigationController)
            }
            #expect(navControllers.map(\.navigationBar.prefersLargeTitles) == Array(repeating: true, count: 5))
            return
        }

        let vcs = try #require(tabBar.viewControllers)
        for vc in vcs {
            let nav = try #require(vc as? UINavigationController)
            #expect(nav.navigationBar.prefersLargeTitles == true)
        }
    }

    @Test
    func `Navigation bars have correct accessibility identifiers`() throws {
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()

        if #available(iOS 18.0, *) {
            let navIDs = try materializedControllers(from: tabBar)
                .map { controller in
                    try #require((controller as? UINavigationController)?.navigationBar.accessibilityIdentifier)
                }
            #expect(navIDs == ["nav.albums", "nav.artists", "nav.songs", "nav.playlist", "nav.search"])
            return
        }

        let vcs = try #require(tabBar.viewControllers)
        let navIDs = vcs.compactMap { ($0 as? UINavigationController)?.navigationBar.accessibilityIdentifier }
        #expect(navIDs == ["nav.albums", "nav.artists", "nav.songs", "nav.playlist", "nav.search"])
    }

    @Test
    func `Browse roots open Settings from a gear that carries the download count`() throws {
        guard #available(iOS 18.0, *) else { return }
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()
        let roots = materializedControllers(from: tabBar).compactMap { controller in
            (controller as? UINavigationController)?.viewControllers.first
        }
        let browse = roots.compactMap { $0 as? LibraryListViewController }
        #expect(browse.count == TabBarController.leadingDestinations.count)
        func gears() throws -> [UIBarButtonItem] {
            try browse.map { root in
                root.loadViewIfNeeded()
                return try #require(root.navigationItem.leftBarButtonItem)
            }
        }
        for gear in try gears() {
            #expect(gear.accessibilityLabel == String(localized: "Settings"))
            #expect(gear.accessibilityValue == nil)
        }
        // Its bar belongs to the search field.
        let search = try #require(roots.first { $0 is SearchViewController })
        #expect(search.navigationItem.leftBarButtonItem == nil)

        tabBar.showActiveDownloads(count: 3)
        for gear in try gears() {
            #expect(gear.accessibilityValue == String(localized: "\(3) downloads in progress"))
            if #available(iOS 26.0, *) {
                #expect(gear.badge == .count(3))
            }
        }
        tabBar.showActiveDownloads(count: 0)
        for gear in try gears() {
            #expect(gear.accessibilityValue == nil)
            if #available(iOS 26.0, *) {
                #expect(gear.badge == nil)
            }
        }
        // The symbol the gear wears before iOS 26 exists.
        #expect(UIImage(systemName: "gear.badge") != nil)
    }

    @Test
    func `Select mode takes the gear's place until it ends`() throws {
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()
        let navigationController = try #require(tabBar.navigationController(for: .albums, creating: true))
        let albums = try #require(navigationController.viewControllers.first as? LibraryListViewController)
        albums.loadViewIfNeeded()
        let gear = try #require(albums.navigationItem.leftBarButtonItem)

        albums.setEditing(true, animated: false)
        #expect(albums.navigationItem.leftBarButtonItem !== gear)
        albums.setEditing(false, animated: false)
        #expect(albums.navigationItem.leftBarButtonItem === gear)
    }

    @Test
    func `Tab bar configures native popup progress`() {
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()

        #expect(tabBar.popupBar.customBarViewController == nil)
        #expect(tabBar.popupBar.barStyle == .floating)
        #expect(tabBar.popupBar.progressViewStyle == .bottom)
    }

    @Test
    func `Now playing controller hosts the page container`() {
        let sandbox = TestLibrarySandbox()
        let controller = NowPlayingCompactController(environment: sandbox.makeEnvironment())
        controller.loadViewIfNeeded()

        #expect(controller.pageViewController.parent === controller)
        let pagesView = controller.view.subviews.first { $0.accessibilityIdentifier == "nowplaying.pages" }
        #expect(pagesView != nil)
    }

    @Test
    func `Now playing page container centers its initial page`() throws {
        let sandbox = TestLibrarySandbox()
        let controller = NowPlayingCompactPageController(environment: sandbox.makeEnvironment())
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.view.layoutIfNeeded()

        let scrollView = try #require(findScrollView(in: controller.view))

        #expect(scrollView.bounds.width > 0)
        #expect(scrollView.contentOffset.x == scrollView.bounds.width)
    }

    @Test
    func `Tab bar preloads the now playing popup controller view once installed`() throws {
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()
        #expect(tabBar.nowPlayingPopupContentViewController == nil)

        let host = UIViewController()
        host.addChild(tabBar)
        host.view.addSubview(tabBar.view)
        tabBar.didMove(toParent: host)

        let controller = try #require(tabBar.nowPlayingPopupContentViewController)
        #expect(controller.isViewLoaded)
        #expect(controller.pageViewController.parent === controller)
    }

    @Test
    func `Tab bar starts on the library tab`() {
        let sandbox = TestLibrarySandbox()
        let tabBar = TabBarController(environment: sandbox.makeEnvironment())
        tabBar.loadViewIfNeeded()

        #expect(tabBar.selectedIndex == 0)
    }

    @Test
    func `Now playing prefers a hidden status bar`() {
        let sandbox = TestLibrarySandbox()
        let controller = NowPlayingCompactController(environment: sandbox.makeEnvironment())

        #expect(controller.prefersStatusBarHidden)
    }

    @available(iOS 18.0, *)
    private func materializedControllers(from tabBar: TabBarController) -> [UIViewController] {
        (0 ..< tabBar.tabs.count).compactMap { index in
            tabBar.selectedIndex = index
            tabBar.view.layoutIfNeeded()
            return tabBar.selectedViewController
        }
    }

    private func findScrollView(in view: UIView) -> UIScrollView? {
        if let scrollView = view as? UIScrollView,
           scrollView.bounds.width > 0
        {
            return scrollView
        }

        for subview in view.subviews {
            if let scrollView = findScrollView(in: subview) {
                return scrollView
            }
        }

        return nil
    }
}

@MainActor
private final class ScrollHostViewController: UIViewController {
    let scrollView = UIScrollView()

    override func loadView() {
        view = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        view.backgroundColor = .systemBackground
        scrollView.frame = view.bounds
        scrollView.contentSize = CGSize(width: view.bounds.width, height: 2000)
        view.addSubview(scrollView)
    }
}
