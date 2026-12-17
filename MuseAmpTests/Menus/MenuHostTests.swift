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

    @Test
    func `a queue row leaves only once its menu has closed`() async throws {
        let (host, performer, _, _) = makeHost(at: .queue, facts: MenuFixtures.facts(playerIndex: 3))
        let request = host.makeRequest(.queueItem(index: 5, song: MenuFixtures.hello))
        let facts = MenuFixtures.facts(playerIndex: 3)
        let remove = try #require(MenuFixtures.item(.removeFromQueue, in: MenuPlanner.plan(request, facts: facts)))
        let play = try #require(MenuFixtures.item(.playFromHere, in: MenuPlanner.plan(request, facts: facts)))

        host.contextMenuWillDisplay()
        host.perform(remove, request: request, facts: facts)
        host.perform(play, request: request, facts: facts)

        // Play from Here runs at once; the row stays until the dismiss
        // animation ends, so the menu shrinks back onto it.
        await waitUntil("Play from Here ran") { !performer.calls.isEmpty }
        #expect(performer.calls == ["playQueue 5"])
        #expect(host.isShowingContextMenu)

        host.contextMenuWillEnd(animator: nil)

        await waitUntil("the song left the queue") { performer.calls.count == 2 }
        #expect(performer.calls == ["playQueue 5", "removeFromQueue 5"])
        #expect(!host.isShowingContextMenu)
    }

    @Test
    func `an item no longer offered when picked does nothing`() async throws {
        let (host, performer, source, _) = makeHost()
        let request = host.makeRequest(hello) { [MenuFixtures.hello] }
        let facts = MenuFixtures.facts()
        let plan = MenuPlanner.plan(request, facts: facts)
        let export = try #require(MenuFixtures.item(.export, in: plan))
        let play = try #require(MenuFixtures.item(.play, in: plan))
        let download = try #require(MenuFixtures.item(
            .download,
            in: MenuPlanner.plan(request, facts: MenuFixtures.facts(downloaded: false)),
        ))

        // The file went while the menu was open; the server too.
        source.quick = MenuFixtures.facts(downloaded: false, offline: true)
        host.perform(export, request: request, facts: facts)
        host.perform(download, request: request, facts: MenuFixtures.facts(downloaded: false))
        host.perform(play, request: request, facts: facts)

        await waitUntil("Play ran") { !performer.calls.isEmpty }
        #expect(performer.calls == ["play t1 in t1"])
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
        // The header titles the first section; every section is inline.
        let sections = try #require(recorder.opened.first)
        #expect(sections.count == 6)
        #expect((sections.first as? UIMenu)?.title == "Hello")
        #expect(sections.allSatisfy { ($0 as? UIMenu)?.options.contains(.displayInline) == true })
        #expect(sections.dropFirst().allSatisfy { ($0 as? UIMenu)?.title.isEmpty == true })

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
    func `VoiceOver gets the whole menu, a submenu's picks named after both`() {
        let (host, _, _, _) = makeHost()
        let names = host.accessibilityActions(hello).map(\.name)
        func pick(_ submenu: String, _ choice: String) -> String {
            String(localized: "\(submenu): \(choice)")
        }
        let addTo = String(localized: "Add to Playlist")
        let copy = String(localized: "Copy")
        #expect(names == [
            String(localized: "Play"),
            String(localized: "Play Next"),
            String(localized: "Add to Queue"),
            String(localized: "Like"),
            pick(addTo, "Liked Songs"),
            pick(addTo, "Mix"),
            pick(addTo, "Road Trip"),
            pick(addTo, String(localized: "New Playlist…")),
            String(localized: "Go to Album"),
            // Waits for the credits; chosen, it goes to the main artist.
            String(localized: "Go to Artist"),
            String(localized: "Export"),
            String(localized: "Export Lyrics"),
            String(localized: "Reload Lyrics"),
            pick(copy, String(localized: "Song Name")),
            pick(copy, String(localized: "Artist Name")),
            pick(copy, String(localized: "Album Name")),
            pick(copy, String(localized: "Song ID")),
            pick(copy, String(localized: "Album ID")),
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

        // A server song not on this device has no cover here to repair.
        var serverSong = MenuFixtures.skyfall
        serverSong.trackID = "1440000002"
        serverSong.albumID = "1440000000"
        let notDownloaded = source.quickFacts(for: MenuRequest(subject: .song(serverSong), place: place))
        #expect(notDownloaded.downloadedTrackIDs.isEmpty)
        #expect(notDownloaded.repairableTrackIDs.isEmpty)
    }

    @Test
    func `picking Liked Songs likes each song once`() throws {
        let environment = TestLibrarySandbox().makeEnvironment()
        let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(.search))
        #expect(environment.playbackController.toggleLiked(MenuFixtures.hello) == .liked)

        host.addToPlaylist([MenuFixtures.hello, MenuFixtures.skyfall], playlistID: Playlist.likedSongsPlaylistID)
        host.addToPlaylist([MenuFixtures.skyfall], playlistID: Playlist.likedSongsPlaylistID)

        let liked = try #require(environment.playlistStore.likedSongsPlaylist()?.songs)
        #expect(liked.map(\.trackID).sorted() == ["t1", "t2"])
        #expect(environment.playlistStore.isLiked(trackID: "t2"))
    }

    @Test
    func `the toast names the playlist and how many songs went in`() {
        #expect(PlaylistFeedbackPresenter.addedTitle(count: 1, playlistName: "Mix") == "Added to Mix")
        #expect(PlaylistFeedbackPresenter.addedTitle(count: 3, playlistName: "Mix") == "Added 3 Songs to Mix")
    }

    @Test
    func `Play on a song without a file asks to download it`() async throws {
        let environment = TestLibrarySandbox().makeEnvironment()
        let controller = UIViewController()
        let host = MenuHost(environment: environment, viewController: controller, place: MenuPlace(.album(id: "al1")))
        try await withWindow(showing: controller) { _ in
            await host.play([MenuFixtures.hello], context: [MenuFixtures.hello, MenuFixtures.skyfall])

            let alert = try #require(controller.presentedViewController as? UIAlertController)
            #expect(alert.title == String(localized: "Download"))
            #expect(alert.message == String(localized: "Download this song before playing."))
            #expect(alert.actions.map(\.title) == [String(localized: "Cancel"), String(localized: "Download")])
            #expect(environment.playbackController.latestSnapshot.queue.isEmpty)
            controller.dismiss(animated: false)
        }
    }

    @Test
    func `a list plays its downloaded songs, each with its file`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let record = try await sandbox.ingestTrack(
            makeMockTrack(trackID: "1440000001", relativePath: "Adele/25/Hello.m4a", title: "Hello", artistName: "Adele"),
            into: environment.libraryDatabase,
        )
        let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(.songs(artistKey: nil)))

        let tracks = host.playableTracks(for: [MenuFixtures.skyfall, SongRef(record), MenuFixtures.hello])

        #expect(tracks.map(\.id) == ["1440000001"])
        #expect(tracks.first?.localFileURL == environment.paths.absoluteAudioURL(for: record.relativePath))
        #expect(host.playableTracks(for: [MenuFixtures.hello]).isEmpty)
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
    func `a library row and a download keep their album`() {
        let row = LibrarySongRow(
            trackID: "t1",
            albumID: "al1",
            title: "Hello",
            artistName: "Adele",
            albumTitle: "25",
            durationSeconds: 295.4,
            relativePath: "Adele/25/Hello.m4a",
        )
        let fromRow = SongRef(row)
        #expect(fromRow.albumID == "al1")
        #expect(fromRow.albumTitle == "25")
        #expect(fromRow.durationMillis == 295_400)
        #expect(fromRow.playlistEntry.albumID == "al1")

        let task = ActiveDownloadTask(
            id: "task-1",
            trackID: "t2",
            albumID: "al2",
            url: nil,
            title: "Skyfall",
            artistName: "Adele",
            albumName: "Skyfall",
            artworkURL: URL(string: "https://music.example.com/rest/getCoverArt?id=al2&t=token"),
            destinationRelativePath: "Adele/Skyfall/Skyfall.m4a",
            progress: 0,
            speed: 0,
            retryCount: 0,
            state: .failed,
            lastError: nil,
            queueOrder: 0,
        )
        let fromTask = SongRef(task)
        #expect(fromTask.trackID == "t2")
        #expect(fromTask.albumID == "al2")
        #expect(fromTask.albumTitle == "Skyfall")
        // A resolved cover is signed for this session.
        #expect(fromTask.artworkURL == nil)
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
