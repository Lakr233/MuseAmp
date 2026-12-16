import Combine
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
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
    func `Tapping the open sidebar entry goes back to its root list`() {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let mainController = MainController(environment: environment)
        mainController.loadViewIfNeeded()
        mainController.transitionToMode(.relaxed)
        mainController.selectDestination(.albums)
        let albums = mainController.contentNavigationController(for: .albums)
        albums.pushViewController(
            makeAlbumPage(id: "al-1", environment: environment),
            animated: false,
        )

        mainController.sidebarViewController.onItemTapped(.destination(.albums))
        #expect(albums.viewControllers.count == 1)
    }

    @Test
    func `Tapping another sidebar entry keeps the pages of the one left`() {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let mainController = MainController(environment: environment)
        mainController.loadViewIfNeeded()
        mainController.transitionToMode(.relaxed)
        mainController.selectDestination(.albums)
        let albums = mainController.contentNavigationController(for: .albums)
        albums.pushViewController(
            makeAlbumPage(id: "al-1", environment: environment),
            animated: false,
        )

        mainController.sidebarViewController.onItemTapped(.destination(.songs))
        #expect(mainController.selectedDestination == .songs)
        #expect(albums.viewControllers.count == 2)
    }

    @Test
    func `Downloads stays while its page is open after the queue empties`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let sidebar = SidebarViewController(environment: environment)
        var fallbacks: [RootDestination] = []
        sidebar.onFallbackDestination = { fallbacks.append($0) }
        sidebar.loadViewIfNeeded()

        environment.downloadManager.tasksPublisher.send([makeDownloadTask()])
        try await Task.sleep(for: .milliseconds(200))
        sidebar.selectItem(.destination(.downloads))
        #expect(sidebar.listedItems.contains(.destination(.downloads)))

        environment.downloadManager.tasksPublisher.send([])
        try await Task.sleep(for: .milliseconds(200))
        #expect(fallbacks.isEmpty)
        #expect(sidebar.listedItems.contains(.destination(.downloads)))

        sidebar.selectItem(.destination(.albums))
        #expect(!sidebar.listedItems.contains(.destination(.downloads)))
    }

    @Test
    func `Downloads is listed while the queue has tasks or its page is open`() {
        #expect(SidebarViewController.isDownloadsListed(hasDownloadTasks: true, selection: .destination(.albums)))
        #expect(SidebarViewController.isDownloadsListed(hasDownloadTasks: false, selection: .destination(.downloads)))
        #expect(!SidebarViewController.isDownloadsListed(hasDownloadTasks: false, selection: .destination(.albums)))
        #expect(!SidebarViewController.isDownloadsListed(hasDownloadTasks: false, selection: .playlist(UUID())))
    }
}

// MARK: - Helpers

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
