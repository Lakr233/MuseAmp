import Combine
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

// MARK: - Sidebar

@Suite(.serialized)
@MainActor
struct SidebarNavigationTests {
    @Test
    func `Navigation the app starts moves the sidebar highlight`() {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let playlist = environment.playlistStore.createPlaylist(name: "Imported")
        let mainController = MainController(environment: environment)
        mainController.loadViewIfNeeded()
        mainController.transitionToMode(.relaxed)
        let sidebar = mainController.sidebarViewController
        sidebar.loadViewIfNeeded()

        mainController.openPlaylistDetail(playlistID: playlist.id)
        #expect(sidebar.selectedPlaylistID == playlist.id)

        mainController.selectDestination(.songs)
        #expect(sidebar.selectedPlaylistID == nil)
        #expect(sidebar.selectedDestination == .songs)
    }

    @Test
    func `The open playlist stays listed when it is not among the most recent`() {
        let now = Date()
        let playlists = (0 ..< 12).map { index in
            makePlaylist(name: "P\(index)", updatedAt: now.addingTimeInterval(TimeInterval(-index * 60)))
        }
        let oldest = playlists[11]

        let listed = SidebarViewController.sidebarPlaylists(playlists, keeping: oldest.id, limit: 8)
        #expect(listed.count == 9)
        #expect(listed.last?.id == oldest.id)

        let recent = SidebarViewController.sidebarPlaylists(playlists, keeping: playlists[0].id, limit: 8)
        #expect(recent.count == 8)
    }

    @Test
    func `Tapping another sidebar entry keeps its pages and tapping the open one goes back to its root list`() {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let mainController = MainController(environment: environment)
        mainController.loadViewIfNeeded()
        mainController.transitionToMode(.relaxed)
        mainController.selectDestination(.albums)
        let albums = mainController.contentNavigationController(for: .albums)
        albums.pushViewController(makeAlbumPage(id: "al-1", environment: environment), animated: false)
        let sidebar = mainController.sidebarViewController

        sidebar.onItemTapped(.destination(.songs))
        #expect(mainController.selectedDestination == .songs)
        sidebar.onItemTapped(.destination(.albums))
        #expect(albums.viewControllers.count == 2)

        sidebar.onItemTapped(.destination(.albums))
        #expect(albums.viewControllers.count == 1)
    }

    @Test
    func `Downloads stays while its page is open after the queue empties`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let sidebar = SidebarViewController(environment: environment)
        sidebar.loadViewIfNeeded()

        environment.downloadManager.tasksPublisher.send([makeDownloadTask()])
        // Read in the same turn: the manager republishes its own, empty, tasks
        // when the network monitor reports.
        sidebar.selectItem(.destination(.albums))
        #expect(sidebar.listedItems.contains(.destination(.downloads)), "listed while the queue has tasks")
        try await Task.sleep(for: .milliseconds(200))
        sidebar.selectItem(.destination(.downloads))
        #expect(sidebar.listedItems.contains(.destination(.downloads)))

        environment.downloadManager.tasksPublisher.send([])
        try await Task.sleep(for: .milliseconds(200))
        #expect(sidebar.selectedDestination == .downloads)
        #expect(sidebar.listedItems.contains(.destination(.downloads)))

        sidebar.selectItem(.destination(.albums))
        #expect(!sidebar.listedItems.contains(.destination(.downloads)))
    }

    @Test
    func `a menu open when the sidebar goes lets its held playlist updates through (review-p3 M4)`() {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let sidebar = SidebarViewController(environment: environment)
        sidebar.loadViewIfNeeded()

        // A playlist added while a row's menu shows waits for the menu.
        sidebar.menus.contextMenuWillDisplay()
        let playlist = environment.playlistStore.createPlaylist(name: "Held", songs: [])
        sidebar.reloadPlaylistsSection()
        #expect(!sidebar.listedItems.contains(.playlist(playlist.id)))

        // The menu's end never comes (a fold, a resize): leaving lets it in.
        sidebar.viewWillDisappear(false)
        #expect(sidebar.listedItems.contains(.playlist(playlist.id)))
        withExtendedLifetime(sandbox) {}
    }
}

// MARK: - Helpers

private func makePlaylist(name: String, updatedAt: Date) -> MuseAmpDatabaseKit.Playlist {
    var playlist = MuseAmpDatabaseKit.Playlist(name: name)
    playlist.updatedAt = updatedAt
    return playlist
}

private func makeDownloadTask() -> ActiveDownloadTask {
    ActiveDownloadTask(
        id: "task-1",
        trackID: "so-1",
        albumID: "al-1",
        url: nil,
        title: "Song",
        artistName: "Artist",
        albumName: "Album",
        artworkURL: nil,
        destinationRelativePath: "Artist/Album/Song.m4a",
        progress: 0,
        speed: 0,
        retryCount: 0,
        state: .waiting,
        lastError: nil,
        queueOrder: 0,
    )
}
