import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing
import UIKit

/// What a screen gets from its `MenuHost`.
@Suite(.serialized)
@MainActor
struct MenuHostTests {
    private let hello = MenuSubject.song(MenuFixtures.hello)

    private func makeHost(
        at screen: MenuPlace.Screen = .songs(artistKey: nil),
        facts: MenuFacts = MenuFixtures.facts(),
        loadedLater: MenuFacts = MenuFacts(loaded: []),
    ) -> (MenuHost, RecordingMenuPerformer, FakeMenuFactsSource, UIViewController) {
        let controller = UIViewController()
        let performer = RecordingMenuPerformer()
        let source = FakeMenuFactsSource(quick: facts, loadedLater: loadedLater)
        let host = MenuHost(
            environment: TestLibrarySandbox().makeEnvironment(),
            viewController: controller,
            place: MenuPlace(screen),
            factsSource: source,
            performer: performer,
        )
        return (host, performer, source, controller)
    }

    // MARK: Asking first

    @Test
    func `a red action asks first and Cancel performs nothing`() async throws {
        let (host, performer, _, controller) = makeHost()
        try await withWindow(showing: controller) { _ in
            let request = host.makeRequest(hello)
            let facts = MenuFixtures.facts()
            let delete = try #require(MenuFixtures.item(.deleteFromLibrary, in: MenuPlanner.plan(request, facts: facts)))

            host.perform(delete, request: request, facts: facts)

            let alert = try #require(controller.presentedViewController as? UIAlertController)
            #expect(alert.title == String(localized: "Delete Song"))
            #expect(alert.message == "Delete \"Hello\" from your saved songs? This cannot be undone.")
            #expect(alert.actions.map(\.title) == [String(localized: "Cancel"), String(localized: "Delete from Library")])
            #expect(alert.actions.map(\.style) == [.cancel, .destructive])
            #expect(alert.preferredAction === alert.actions.last)

            // Cancel, or a fold tearing the alert down, leaves the song.
            controller.dismiss(animated: false)
            await waitUntil("the alert is gone") { controller.presentedViewController == nil }
            await Task.yield()
            #expect(performer.calls.isEmpty)
        }
    }

    @Test
    func `removing from the playlist asks with the playlist's own words`() async throws {
        var row = MenuFixtures.hello
        row.entryID = "e1"
        let (host, performer, _, controller) = makeHost(at: .playlist(id: MenuFixtures.mixID))
        try await withWindow(showing: controller) { _ in
            let request = host.makeRequest(.song(row))
            let facts = MenuFixtures.facts()
            let remove = try #require(MenuFixtures.item(.removeFromPlaylist, in: MenuPlanner.plan(request, facts: facts)))

            host.perform(remove, request: request, facts: facts)

            let alert = try #require(controller.presentedViewController as? UIAlertController)
            #expect(alert.title == String(localized: "Move Out Song"))
            #expect(alert.message == "Move \"Hello\" out of this playlist?")
            #expect(alert.actions.last?.title == String(localized: "Remove from Playlist"))
            #expect(alert.actions.last?.style == .destructive)
            controller.dismiss(animated: false)
            #expect(performer.calls.isEmpty)
        }
    }

    @Test
    func `taking a song off the queue does not ask`() async throws {
        let (host, performer, _, controller) = makeHost(at: .queue, facts: MenuFixtures.facts(playerIndex: 3))
        let request = host.makeRequest(.queueItem(index: 5, song: MenuFixtures.hello))
        let facts = MenuFixtures.facts(playerIndex: 3)
        let remove = try #require(MenuFixtures.item(.removeFromQueue, in: MenuPlanner.plan(request, facts: facts)))

        host.perform(remove, request: request, facts: facts)

        #expect(controller.presentedViewController == nil)
        await waitUntil("the song left the queue") { !performer.calls.isEmpty }
        #expect(performer.calls == ["removeFromQueue 5"])
    }

    // MARK: Performing

    @Test
    func `Play reads the list on screen when tapped`() async throws {
        let (host, performer, _, _) = makeHost()
        let list = PlayContextHolder()
        let request = host.makeRequest(hello) { list.songs }
        let facts = MenuFixtures.facts()
        let play = try #require(MenuFixtures.item(.play, in: MenuPlanner.plan(request, facts: facts)))

        list.songs = [MenuFixtures.hello, MenuFixtures.skyfall]
        host.perform(play, request: request, facts: facts)

        await waitUntil("Play ran") { !performer.calls.isEmpty }
        #expect(performer.calls == ["play t1 in t1,t2"])
    }

    @Test
    func `a pick in a submenu carries its argument`() async throws {
        let (host, performer, _, _) = makeHost()
        let request = host.makeRequest(hello)
        let facts = MenuFixtures.facts()
        let plan = MenuPlanner.plan(request, facts: facts)
        let picks = plan.sections.flatMap(\.self).flatMap { node -> [MenuPlanItem] in
            guard case let .submenu(submenu) = node else {
                return []
            }
            return submenu.sections.flatMap(\.self)
        }
        let mix = try #require(picks.first { $0.argument == .playlist(MenuFixtures.mixID) })
        let newPlaylist = try #require(picks.first { $0.action == .newPlaylist })
        let songID = try #require(picks.first { $0.title == String(localized: "Song ID") })

        for pick in [mix, newPlaylist, songID] {
            host.perform(pick, request: request, facts: facts)
        }

        await waitUntil("the three picks ran") { performer.calls.count == 3 }
        #expect(performer.calls == [
            "addToPlaylist t1 \(MenuFixtures.mixID.uuidString)",
            "addToNewPlaylist t1",
            "copy t1",
        ])
    }

    // MARK: Surfaces

    @Test
    func `a long-press menu is identified by its subject and planned when it opens`() {
        let (host, _, _, _) = makeHost()
        let configuration = host.contextMenu(hello)
        #expect(MenuItemID(identifier: configuration.identifier) == MenuItemID(hello))

        let menu = host.menu(for: hello)
        #expect(menu.title == "Hello")
        #expect(menu.children.count == 6)
    }

    @Test
    func `the page button is titled More and keeps one deferred root`() throws {
        let (host, _, _, _) = makeHost(at: .album(id: "al1"))
        let album = AlbumRef(id: "al1", title: "25", artistName: "Adele", origin: .library)
        let button = host.pageButton(.album(album))

        #expect(button.title == String(localized: "More"))
        #expect(button.accessibilityLabel == String(localized: "More"))
        #expect(button.accessibilityIdentifier == "album.more")
        #expect(button.image != nil)
        let menu = try #require(button.menu)
        #expect(menu.children.count == 1)
        #expect(menu.children.first is UIDeferredMenuElement)
    }

    @Test
    func `a button menu is planned each time it opens and resolves credits later`() async throws {
        let (host, _, source, _) = makeHost(
            at: .nowPlaying,
            loadedLater: MenuFacts(loaded: [.credits], credits: ["t1": [MenuFixtures.ed]]),
        )
        let recorder = HostDeferredRecorder()
        host.deferredFactory = { provider in
            recorder.providers.append(provider)
            return UIMenu(title: "placeholder", children: [])
        }
        let menu = host.buttonMenu(hello)
        #expect(menu.children.count == 1)

        let root = try #require(recorder.providers.first)
        root { recorder.opened.append($0) }
        let inline = try #require(recorder.opened.first?.first as? UIMenu)
        #expect(inline.title == "Hello")
        #expect(inline.options.contains(.displayInline))
        #expect(inline.children.count == 6)

        // Go to Artist waits for the credits in its own deferred element.
        #expect(recorder.providers.count == 2)
        let credits = recorder.providers[1]
        credits { recorder.opened.append($0) }
        await waitUntil("the credits arrived") { recorder.opened.count == 2 }
        #expect(source.asyncLoads == [[.credits]])
        #expect(recorder.opened[1].compactMap { ($0 as? UIAction)?.title } == [String(localized: "Go to Artist")])

        // Opening again plans again.
        root { recorder.opened.append($0) }
        #expect(recorder.opened.count == 3)
    }

    @Test
    func `the trailing swipe is the red action and asks before it runs`() async throws {
        let (host, performer, _, controller) = makeHost()
        try await withWindow(showing: controller) { _ in
            let swipe = try #require(host.trailingSwipe(hello))
            let action = try #require(swipe.actions.first)
            #expect(action.title == String(localized: "Delete"))
            #expect(action.style == .destructive)

            let recorder = HostDeferredRecorder()
            action.handler(action, UIView()) { recorder.swipeResults.append($0) }

            #expect(recorder.swipeResults == [false])
            #expect(controller.presentedViewController is UIAlertController)
            controller.dismiss(animated: false)
            #expect(performer.calls.isEmpty)
        }
        let (serverHost, _, _, _) = makeHost(at: .search, facts: MenuFixtures.facts(downloaded: false))
        #expect(serverHost.trailingSwipe(hello) == nil)
    }

    @Test
    func `VoiceOver gets the menu's plain actions`() {
        let (host, _, _, _) = makeHost()
        let names = host.accessibilityActions(hello).map(\.name)
        #expect(names == [
            String(localized: "Play"),
            String(localized: "Play Next"),
            String(localized: "Add to Queue"),
            String(localized: "Like"),
            String(localized: "Go to Album"),
            String(localized: "Export"),
            String(localized: "Export Lyrics"),
            String(localized: "Reload Lyrics"),
            String(localized: "Repair Album Artwork"),
            String(localized: "Delete from Library"),
        ])
    }
}

/// Facts read from the app's own stores.
@Suite(.serialized)
@MainActor
struct LiveMenuFactsTests {
    @Test
    func `live facts read the file, the server ID, the playlists and Liked Songs`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let record = try await sandbox.ingestTrack(
            makeMockTrack(trackID: "1440000001", relativePath: "Adele/25/Hello.m4a", title: "Hello", artistName: "Adele"),
            into: environment.libraryDatabase,
        )
        let song = SongRef(record)
        let mix = environment.playlistStore.createPlaylist(name: "Mix")
        #expect(environment.playlistStore.addSong(song.playlistEntry, to: mix.id))
        #expect(environment.playbackController.toggleLiked(song) == .liked)

        let source = LiveMenuFactsSource(environment: environment)
        let place = MenuPlace(.songs(artistKey: nil))
        let facts = source.quickFacts(for: MenuRequest(subject: .song(song), place: place))

        #expect(facts.downloadedTrackIDs == ["1440000001"])
        #expect(facts.repairableTrackIDs == ["1440000001"])
        #expect(facts.likedTrackIDs == ["1440000001"])
        #expect(facts.playlists.contains { $0.id == mix.id && $0.name == "Mix" })
        #expect(facts.playlists.contains { $0.isLiked && $0.id == Playlist.likedSongsPlaylistID })

        let elsewhere = source.quickFacts(for: MenuRequest(subject: .song(MenuFixtures.skyfall), place: place))
        #expect(elsewhere.downloadedTrackIDs.isEmpty)
        #expect(elsewhere.likedTrackIDs.isEmpty)
    }

    @Test
    func `adding a song a playlist holds already adds another copy`() throws {
        let environment = TestLibrarySandbox().makeEnvironment()
        let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(.search))
        let mix = environment.playlistStore.createPlaylist(name: "Mix")

        host.addToPlaylist([MenuFixtures.hello], playlistID: mix.id)
        host.addToPlaylist([MenuFixtures.hello], playlistID: mix.id)

        let songs = try #require(environment.playlistStore.playlist(for: mix.id)?.songs)
        #expect(songs.map(\.trackID) == ["t1", "t1"])
        #expect(Set(songs.map(\.entryID)).count == 2)
        #expect(songs.allSatisfy { $0.albumID == "al1" })
    }
}

/// M1: the album page's menus know which album they are on, even when
/// the page opened from a song alone and learned the album ID later.
@Suite(.serialized)
@MainActor
struct AlbumPageMenuPlaceTests {
    @Test
    func `the album page's place follows the resolved album`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase { url in
            AudioFileInspection(
                metadata: ImportedTrackMetadata(
                    trackID: url.deletingPathExtension().lastPathComponent,
                    albumID: "album-1",
                    title: "",
                    artistName: "",
                    albumTitle: "",
                    sourceKind: .unknown,
                ),
                embeddedArtwork: nil,
            )
        }
        let environment = AppEnvironment(databaseManager: database.databaseManager)
        try await sandbox.ingestTrack(
            makeMockTrack(trackID: "so-1", relativePath: "Artist/Album/so-1.m4a", title: "One"),
            into: environment.libraryDatabase,
        )

        let page = AlbumDetailViewController(
            reference: AlbumReference(albumID: nil, songID: "so-1", title: "Album", artistName: "Artist"),
            environment: environment,
        )
        page.loadViewIfNeeded()
        await waitUntil("the page shows the song") { page.tracks.map(\.id) == ["so-1"] }

        #expect(page.menus.place == MenuPlace(.album(id: "album-1")))
        #expect(page.menus.playbackSource == .album(id: "album-1"))
        withExtendedLifetime(sandbox) {}
    }
}

/// B2: a song liked or saved from a menu keeps its album.
@Suite(.serialized)
@MainActor
struct SongRefEntryTests {
    private static func serverSong(artwork: Artwork?) -> CatalogSong {
        CatalogSong(
            id: "1440000002",
            type: "songs",
            href: nil,
            attributes: CatalogSongAttributes(
                name: "Skyfall",
                artistName: "Adele",
                albumName: "Skyfall",
                durationInMillis: 286_000,
                trackNumber: 1,
                artwork: artwork,
            ),
            relationships: nil,
        )
    }

    @Test
    func `liking a server song keeps its album and its plain cover URL`() throws {
        let environment = TestLibrarySandbox().makeEnvironment()
        let cover = "https://example.com/covers/{w}x{h}bb.jpg"
        let song = SongRef(Self.serverSong(artwork: Artwork(width: 600, height: 600, url: cover)), albumID: "1440000000")

        #expect(environment.playbackController.toggleLiked(song) == .liked)

        let entry = try #require(environment.playlistStore.likedSongsPlaylist()?.songs.first)
        #expect(entry.trackID == "1440000002")
        #expect(entry.albumID == "1440000000")
        #expect(entry.albumTitle == "Skyfall")
        #expect(entry.artworkURL == cover)
        #expect(entry.durationMillis == 286_000)
        #expect(entry.trackNumber == 1)
    }

    @Test
    func `a cover signed for this session is never stored`() {
        let signed = Artwork(
            width: 600,
            height: 600,
            url: "https://music.example.com/rest/getCoverArt?id=al-1&u=me&t=token&s=salt",
            coverArtID: "al-1",
        )
        let song = SongRef(Self.serverSong(artwork: signed))
        #expect(song.artworkURL == nil)
        #expect(song.playlistEntry.artworkURL == nil)
    }

    @Test
    func `liking the playing song keeps its album but not its file cover`() throws {
        let environment = TestLibrarySandbox().makeEnvironment()
        let track = PlaybackTrack(
            id: "t1",
            title: "Hello",
            artistName: "Adele",
            albumName: "25",
            albumID: "al1",
            artworkURL: URL(fileURLWithPath: "/tmp/cover.jpg"),
            durationInSeconds: 295,
        )

        #expect(environment.playbackController.toggleLiked(track) == .liked)

        let entry = try #require(environment.playlistStore.likedSongsPlaylist()?.songs.first)
        #expect(entry.albumID == "al1")
        #expect(entry.albumTitle == "25")
        #expect(entry.artworkURL == nil)
        #expect(SongRef(track).albumID == "al1")
    }

    @Test
    func `a playlist row keeps its row ID and everything it stored`() {
        let entry = PlaylistEntry(
            trackID: "t1",
            title: "Hello",
            artistName: "Adele",
            albumID: "al1",
            albumTitle: "25",
            artworkURL: "https://example.com/a.jpg",
            durationMillis: 295_000,
            trackNumber: 1,
        )
        let song = SongRef(entry)
        #expect(song.entryID == entry.entryID)
        #expect(song.albumID == "al1")
        #expect(song.artworkURL == "https://example.com/a.jpg")
        #expect(song.playlistEntry.entryID != entry.entryID)
        #expect(song.playlistEntry.albumID == "al1")
    }
}

@MainActor
private final class PlayContextHolder {
    var songs: [SongRef] = []
}

@MainActor
private final class HostDeferredRecorder {
    var providers: [MenuRenderer.DeferredProvider] = []
    var opened: [[UIMenuElement]] = []
    var swipeResults: [Bool] = []
}
