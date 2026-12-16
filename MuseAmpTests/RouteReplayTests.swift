@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing
import UIKit

// MARK: - Mapping Between the Two Layouts

struct RootNavigationStateTests {
    private static let album = RoutedPage(route: .album(makeAlbumRoute(id: "al-1")), scroll: .distanceFromTop(120))

    @Test
    func `A sidebar playlist is the Playlist section with its page on top`() {
        let playlistID = UUID()
        let (section, state) = RootNavigationState.section(
            forSidebarPlaylist: playlistID,
            playlistScroll: .distanceFromTop(40),
            pages: [Self.album],
        )
        #expect(section == .playlistList)
        #expect(state.pages.map(\.route) == [.playlist(playlistID), Self.album.route])
        #expect(state.pages.first?.scroll == .distanceFromTop(40))

        let placement = RootNavigationState.sidebarPlacement(for: section, state: state)
        #expect(placement == .playlist(
            playlistID,
            SectionNavigationState(rootScroll: .distanceFromTop(40), pages: [Self.album]),
        ))
    }

    @Test
    func `The sidebar's Downloads entry is the Settings section with its page`() {
        let (section, state) = RootNavigationState.section(
            forSidebarDestination: .downloads,
            rootScroll: .distanceFromTop(10),
            pages: [],
        )
        #expect(section == .settings)
        #expect(state.pages.map(\.route) == [.downloads])
        #expect(state.pages.first?.scroll == .distanceFromTop(10))
    }

    @Test
    func `Other sections keep their pages in the matching sidebar destination`() {
        let state = SectionNavigationState(rootScroll: nil, pages: [Self.album])
        for section in [RootDestination.albums, .songs, .search, .playlistList] {
            #expect(
                RootNavigationState.sidebarPlacement(for: section, state: state) == .destination(section, state),
            )
        }
    }
}

// MARK: - Reading and Rebuilding a Stack

@Suite(.serialized)
@MainActor
struct RouteReplayTests {
    @Test
    func `Pages that already match keep their controllers and the rest are rebuilt`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let root = UIViewController()
        let first = makeAlbumPage(id: "al-1", environment: environment)
        let second = makeAlbumPage(id: "al-2", environment: environment)
        let navigationController = UINavigationController(rootViewController: root)
        navigationController.setViewControllers([root, first, second], animated: false)

        let state = SectionNavigationState(pages: [
            RoutedPage(route: .album(makeAlbumRoute(id: "al-1")), scroll: nil),
            RoutedPage(route: .album(makeAlbumRoute(id: "al-3")), scroll: nil),
        ])
        RouteReplay.replay(state, on: navigationController, environment: environment, scrollRestoration: .loadedPagesOnly)

        let stack = navigationController.viewControllers
        #expect(stack.count == 3)
        #expect(stack[0] === root)
        #expect(stack[1] === first)
        let rebuilt = try #require(stack[2] as? AlbumDetailViewController)
        #expect(rebuilt !== second)
        #expect(rebuilt.album.id == "al-3")
    }

    @Test
    func `A stack is read up to its first page without a route`() {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let navigationController = UINavigationController(rootViewController: UIViewController())
        navigationController.setViewControllers([
            UIViewController(),
            makeAlbumPage(id: "al-1", environment: environment),
            UIViewController(),
            makeAlbumPage(id: "al-2", environment: environment),
        ], animated: false)

        let state = RouteReplay.capture(navigationController)
        #expect(state.pages.map(\.route) == [.album(makeAlbumRoute(id: "al-1"))])
    }

    @Test
    func `An album opened from a song is rebuilt from the song while its album is unknown`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let page = AlbumDetailViewController(
            reference: AlbumReference(albumID: nil, songID: "so-1", title: "Paper Lanterns", artistName: "Artist"),
            environment: environment,
        )
        let route = try #require(LibraryRoutePages.route(of: page))
        guard case let .album(reference) = route else {
            Issue.record("expected an album route")
            return
        }
        #expect(reference.albumID == nil)
        #expect(reference.songID == "so-1")

        let rebuilt = try #require(
            LibraryRoutePages.makePage(for: route, environment: environment) as? AlbumDetailViewController,
        )
        #expect(rebuilt.reference.songID == "so-1")
        #expect(rebuilt.album.attributes.name == "Paper Lanterns")
    }

    @Test
    func `A rebuilt album page keeps the songs it highlighted and the header it showed`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let page = AlbumDetailViewController(
            reference: AlbumReference(album: makeAlbum(id: "al-4"), highlightSongIDs: ["so-2", "so-1"]),
            environment: environment,
        )
        let route = try #require(LibraryRoutePages.route(of: page))

        let rebuilt = try #require(
            LibraryRoutePages.makePage(for: route, environment: environment) as? AlbumDetailViewController,
        )
        #expect(rebuilt.reference.albumID == "al-4")
        #expect(rebuilt.highlightSongIDs == ["so-1", "so-2"])
        #expect(rebuilt.album.attributes.name == "Album al-4")
        #expect(rebuilt.album.attributes.artistName == "Artist")
    }

    @Test
    func `An artist page and its songs are rebuilt by key`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let reference = ArtistReference(name: "Lantern Choir", serverID: "ar-1")
        let artistPage = ArtistDetailViewController(reference: reference, environment: environment)
        let route = try #require(LibraryRoutePages.route(of: artistPage))
        #expect(route == .artist(reference))
        let rebuilt = try #require(
            LibraryRoutePages.makePage(for: route, environment: environment) as? ArtistDetailViewController,
        )
        #expect(rebuilt.reference == reference)

        let songs = SongsViewController(environment: environment, artist: reference)
        let songsRoute = try #require(LibraryRoutePages.route(of: songs))
        #expect(songsRoute == .artistSongs(reference))
        let rebuiltSongs = try #require(
            LibraryRoutePages.makePage(for: songsRoute, environment: environment) as? SongsViewController,
        )
        #expect(rebuiltSongs.artist == reference)

        #expect(LibraryRoutePages.route(of: SongsViewController(environment: environment)) == nil)

        // A spelling or an ID the page learned later keeps it the same page.
        let respelled = ArtistReference(key: reference.key, name: "LANTERN CHOIR", serverID: nil)
        #expect(LibraryRoute.artist(respelled) == .artist(reference))
        #expect(LibraryRoute.artist(reference) != .artistSongs(reference))
        #expect(LibraryRoute.artist(reference) != .artist(ArtistReference(name: "Paper Lanterns")))
    }

    @Test
    func `A scrolled list keeps the same row at the top at another width`() throws {
        let page = RowsViewController(rowHeight: 44, rowCount: 100)
        let navigationController = UINavigationController(rootViewController: page)
        navigationController.view.frame = CGRect(x: 0, y: 0, width: 400, height: 700)
        navigationController.view.layoutIfNeeded()
        let tableView = page.tableView
        let top = tableView.adjustedContentInset.top
        tableView.contentOffset.y = 20 * 44 + 10 - top
        tableView.layoutIfNeeded()

        let position = try #require(ScrollPositionKeeper.capture(in: page))
        #expect(position == .row(IndexPath(row: 20, section: 0), scrolledPast: 10))

        page.rowHeight = 60
        tableView.reloadData()
        navigationController.view.frame.size.width = 900
        navigationController.view.layoutIfNeeded()
        let target = try #require(ScrollPositionKeeper.targetOffset(for: position, in: tableView))
        #expect(target.y == 20 * 60 + 10 - tableView.adjustedContentInset.top)
    }

    @Test
    func `A list at its top stays at the top`() throws {
        let page = RowsViewController(rowHeight: 44, rowCount: 100)
        let navigationController = UINavigationController(rootViewController: page)
        navigationController.view.frame = CGRect(x: 0, y: 0, width: 400, height: 700)
        navigationController.view.layoutIfNeeded()

        let position = try #require(ScrollPositionKeeper.capture(in: page))
        #expect(position == .distanceFromTop(0))
        let target = try #require(ScrollPositionKeeper.targetOffset(for: position, in: page.tableView))
        #expect(target.y == -page.tableView.adjustedContentInset.top)
    }

    @Test
    func `A page still loading its rows gets its position once they arrive`() async throws {
        let page = RowsViewController(rowHeight: 300, rowCount: 1)
        page.isReadyForScrollRestore = false
        let navigationController = UINavigationController(rootViewController: page)
        try await withWindow(showing: navigationController, size: CGSize(width: 400, height: 700)) { _ in
            let tableView = page.tableView
            // Half way into the first row, as read off a page that had all
            // its rows. The one row there now is too short to scroll.
            ScrollPositionKeeper.restore(.row(IndexPath(row: 0, section: 0), scrolledPast: 150), in: page)
            try await Task.sleep(for: .milliseconds(300))
            #expect(tableView.contentOffset.y == -tableView.adjustedContentInset.top)

            page.rowCount = 20
            tableView.reloadData()
            page.isReadyForScrollRestore = true
            await waitUntil("the position is applied once the rows are there") {
                tableView.contentOffset.y == 150 - tableView.adjustedContentInset.top
            }
        }
    }

    @Test
    func `A page that loads for longer than the layout patience still gets its position`() async throws {
        let page = RowsViewController(rowHeight: 300, rowCount: 1)
        page.isReadyForScrollRestore = false
        let navigationController = UINavigationController(rootViewController: page)
        try await withWindow(showing: navigationController, size: CGSize(width: 400, height: 700)) { _ in
            let tableView = page.tableView
            ScrollPositionKeeper.restore(.row(IndexPath(row: 0, section: 0), scrolledPast: 150), in: page)
            // Longer than the three seconds the probe allows for layout.
            try await Task.sleep(for: .milliseconds(3500))

            page.rowCount = 20
            tableView.reloadData()
            page.isReadyForScrollRestore = true
            await waitUntil("the position is applied once the slow page is ready") {
                tableView.contentOffset.y == 150 - tableView.adjustedContentInset.top
            }
        }
    }

    @Test
    func `An album page is ready for its scroll position once it shows its result`() async throws {
        let sandbox = TestLibrarySandbox()
        let page = makeAlbumPage(id: "al-5", environment: sandbox.makeEnvironment())
        page.loadViewIfNeeded()
        #expect(!page.isReadyForScrollRestore)
        try await withWindow(showing: UINavigationController(rootViewController: page)) { _ in
            await waitUntil("the page shows its rows or a message") { page.isReadyForScrollRestore }
        }
    }

    @Test
    func `A page still waiting for its position reports that position`() {
        let page = RowsViewController(rowHeight: 44, rowCount: 100)
        let navigationController = UINavigationController(rootViewController: page)
        navigationController.view.frame = CGRect(x: 0, y: 0, width: 400, height: 700)
        navigationController.view.layoutIfNeeded()

        let pending = ScrollPosition.row(IndexPath(row: 30, section: 0), scrolledPast: 4)
        ScrollPositionKeeper.restore(pending, in: page)
        #expect(ScrollPositionKeeper.capture(in: page) == pending)
    }
}

// MARK: - Root Swaps

@Suite(.serialized)
@MainActor
struct RootSwapNavigationTests {
    @Test
    func `A pushed album is rebuilt in the tab layout and the sidebar keeps its own page`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let mainController = MainController(environment: environment)
        mainController.loadViewIfNeeded()

        mainController.transitionToMode(.relaxed)
        mainController.selectDestination(.songs)
        let sidebarSongs = mainController.contentNavigationController(for: .songs)
        let albumPage = makeAlbumPage(id: "al-1", environment: environment)
        sidebarSongs.pushViewController(albumPage, animated: false)

        mainController.transitionToMode(.compact)
        let tabBar = try #require(mainController.compactTabBarControllerIfLoaded)
        #expect(tabBar.selectedRootDestination == .songs)
        let tabSongs = try #require(tabBar.navigationController(for: .songs, creating: false))
        let tabAlbumPage = try #require(tabSongs.topViewController as? AlbumDetailViewController)
        #expect(tabAlbumPage !== albumPage)
        #expect(tabAlbumPage.album.id == "al-1")
        #expect(albumPage.navigationController === sidebarSongs)

        mainController.transitionToMode(.relaxed)
        #expect(mainController.selectedDestination == .songs)
        #expect(sidebarSongs.viewControllers.count == 2)
        #expect(sidebarSongs.topViewController === albumPage)
    }

    @Test
    func `An album pushed in a tab opens in the sidebar layout`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let mainController = MainController(environment: environment)
        mainController.loadViewIfNeeded()

        mainController.transitionToMode(.compact)
        let tabBar = try #require(mainController.compactTabBarControllerIfLoaded)
        tabBar.selectRootDestination(.albums)
        let tabAlbums = try #require(tabBar.navigationController(for: .albums, creating: true))
        tabAlbums.pushViewController(
            makeAlbumPage(id: "al-9", environment: environment),
            animated: false,
        )

        mainController.transitionToMode(.relaxed)
        #expect(mainController.selectedDestination == .albums)
        #expect(mainController.selectedPlaylistID == nil)
        let sidebarAlbums = mainController.contentNavigationController(for: .albums)
        let rebuilt = try #require(sidebarAlbums.topViewController as? AlbumDetailViewController)
        #expect(rebuilt.album.id == "al-9")
    }

    @Test
    func `Artists has its own tab, and an artist page on it survives a fold and an unfold`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let mainController = MainController(environment: environment)
        mainController.loadViewIfNeeded()

        mainController.transitionToMode(.relaxed)
        mainController.selectDestination(.artists)
        let sidebarArtists = mainController.contentNavigationController(for: .artists)
        let reference = ArtistReference(name: "Lantern Choir")
        let artistPage = ArtistDetailViewController(reference: reference, environment: environment)
        sidebarArtists.pushViewController(artistPage, animated: false)

        mainController.transitionToMode(.compact)
        let tabBar = try #require(mainController.compactTabBarControllerIfLoaded)
        #expect(tabBar.selectedRootDestination == .artists)
        let tabArtists = try #require(tabBar.navigationController(for: .artists, creating: false))
        #expect(tabArtists.viewControllers.first is ArtistsViewController)
        let tabArtistPage = try #require(tabArtists.topViewController as? ArtistDetailViewController)
        #expect(tabArtistPage.reference.key == reference.key)

        mainController.transitionToMode(.relaxed)
        #expect(mainController.selectedDestination == .artists)
        #expect(sidebarArtists.topViewController === artistPage)
    }

    @Test
    func `An artist page and its songs survive a fold and an unfold`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let mainController = MainController(environment: environment)
        mainController.loadViewIfNeeded()

        mainController.transitionToMode(.compact)
        let tabBar = try #require(mainController.compactTabBarControllerIfLoaded)
        tabBar.selectRootDestination(.albums)
        let tabAlbums = try #require(tabBar.navigationController(for: .albums, creating: true))
        let reference = ArtistReference(name: "Lantern Choir")
        let artistPage = ArtistDetailViewController(reference: reference, environment: environment)
        let songsPage = SongsViewController(environment: environment, artist: reference)
        tabAlbums.pushViewController(artistPage, animated: false)
        tabAlbums.pushViewController(songsPage, animated: false)

        mainController.transitionToMode(.relaxed)
        let sidebarAlbums = mainController.contentNavigationController(for: .albums)
        #expect(sidebarAlbums.viewControllers.count == 3)
        let sidebarArtist = try #require(sidebarAlbums.viewControllers.dropFirst().first as? ArtistDetailViewController)
        #expect(sidebarArtist.reference.key == reference.key)
        let sidebarSongs = try #require(sidebarAlbums.topViewController as? SongsViewController)
        #expect(sidebarSongs.artist?.key == reference.key)

        mainController.transitionToMode(.compact)
        #expect(tabAlbums.viewControllers.count == 3)
        #expect(tabAlbums.viewControllers.dropFirst().first === artistPage)
        #expect(tabAlbums.topViewController === songsPage)
    }

    @Test
    func `A playlist open in the sidebar is the Playlists tab's page and comes back selected`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let playlist = environment.playlistStore.createPlaylist(name: "Road Trip")
        let mainController = MainController(environment: environment)
        mainController.loadViewIfNeeded()

        mainController.transitionToMode(.relaxed)
        mainController.openPlaylistDetail(playlistID: playlist.id)

        mainController.transitionToMode(.compact)
        let tabBar = try #require(mainController.compactTabBarControllerIfLoaded)
        #expect(tabBar.selectedRootDestination == .playlistList)
        let tabPlaylists = try #require(tabBar.navigationController(for: .playlistList, creating: false))
        #expect(tabPlaylists.viewControllers.count == 2)
        let playlistPage = try #require(tabPlaylists.topViewController as? PlaylistDetailViewController)
        #expect(playlistPage.playlistID == playlist.id)

        mainController.transitionToMode(.relaxed)
        #expect(mainController.selectedPlaylistID == playlist.id)
        #expect(mainController.sidebarViewController.selectedPlaylistID == playlist.id)
    }

    @Test
    func `The gear opens Settings as a sheet in the tab layout, once`() async throws {
        let sandbox = TestLibrarySandbox()
        let mainController = MainController(environment: sandbox.makeEnvironment())
        try await withWindow(showing: mainController, size: CGSize(width: 1024, height: 768)) { _ in
            // Checked before the run loop turns: on Mac Catalyst, where the
            // tests run, the next trait pass returns the window to its own
            // layout.
            mainController.transitionToMode(.compact)
            let tabBar = try #require(mainController.compactTabBarControllerIfLoaded)
            let openSettings = try #require(tabBar.onOpenSettings)
            openSettings()
            let sheet = try #require(mainController.presentedViewController as? UINavigationController)
            #expect(sheet.viewControllers.first is SettingsViewController)
            openSettings()
            #expect(mainController.presentedViewController === sheet)
            mainController.dismiss(animated: false)
        }
    }

    @Test
    func `Settings or Downloads in the sidebar keeps the last tab and opens as the sheet`() throws {
        let (section, downloads) = RootNavigationState.section(
            forSidebarDestination: .downloads,
            rootScroll: .distanceFromTop(10),
            pages: [],
        )
        var state = RootNavigationState(selectedSection: section)
        state.sections[section] = downloads
        let sheetState = try #require(state.settingsSheetState)
        #expect(sheetState.pages.map(\.route) == [.downloads])
        #expect(RootNavigationState(selectedSection: .songs).settingsSheetState == nil)

        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let tabBar = TabBarController(environment: environment)
        tabBar.loadViewIfNeeded()
        tabBar.selectRootDestination(.songs)
        tabBar.applyNavigationState(state)
        #expect(tabBar.selectedRootDestination == .songs)
        #expect(tabBar.tabNavigationControllers[.settings] == nil)

        let mainController = MainController(environment: environment)
        let sheet = mainController.makeSettingsSheet(state: sheetState)
        #expect(sheet.viewControllers.count == 2)
        #expect(sheet.viewControllers.first is SettingsViewController)
        #expect(sheet.topViewController is DownloadsViewController)
    }

    @Test
    func `Select mode ends when the layout changes`() throws {
        let sandbox = TestLibrarySandbox()
        let mainController = MainController(environment: sandbox.makeEnvironment())
        mainController.loadViewIfNeeded()

        mainController.transitionToMode(.relaxed)
        mainController.selectDestination(.albums)
        let root = try #require(mainController.contentNavigationController(for: .albums).viewControllers.first)
        root.loadViewIfNeeded()
        root.setEditing(true, animated: false)

        mainController.transitionToMode(.compact)
        #expect(!root.isEditing)
    }
}

// MARK: - Helpers

private final class RowsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate,
    ScrollRestoreReadiness
{
    let tableView = UITableView(frame: .zero, style: .plain)
    var rowHeight: CGFloat
    var rowCount: Int
    var isReadyForScrollRestore = true

    init(rowHeight: CGFloat, rowCount: Int) {
        self.rowHeight = rowHeight
        self.rowCount = rowCount
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.estimatedRowHeight = 0
        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(tableView)
    }

    func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        rowCount
    }

    func tableView(_: UITableView, cellForRowAt _: IndexPath) -> UITableViewCell {
        UITableViewCell()
    }

    func tableView(_: UITableView, heightForRowAt _: IndexPath) -> CGFloat {
        rowHeight
    }
}

private func makeAlbum(id: String) -> CatalogAlbum {
    CatalogAlbum(
        id: id,
        type: "albums",
        href: nil,
        attributes: CatalogAlbumAttributes(artistName: "Artist", name: "Album \(id)"),
        relationships: nil,
    )
}

@MainActor
private func makeAlbumPage(id: String, environment: AppEnvironment) -> AlbumDetailViewController {
    AlbumDetailViewController(reference: AlbumReference(album: makeAlbum(id: id)), environment: environment)
}

private func makeAlbumRoute(id: String) -> AlbumReference {
    AlbumReference(album: makeAlbum(id: id))
}
