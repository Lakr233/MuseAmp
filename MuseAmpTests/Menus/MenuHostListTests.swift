import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

/// Album, artist and playlist menus through the host: songs read when a
/// pick needs them, deferred loads that give up, the Playlists preview
/// (B12) and Rename on top (B14).
@Suite(.serialized)
@MainActor
struct MenuHostListTests {
    private let album = MenuSubject.album(MenuFixtures.album25)

    private func makeHost(
        at screen: MenuPlace.Screen = .albums,
        source: MenuFactsSource,
    ) -> (MenuHost, RecordingMenuPerformer, UIViewController) {
        let controller = UIViewController()
        let performer = RecordingMenuPerformer()
        let host = MenuHost(
            environment: TestLibrarySandbox().makeEnvironment(),
            viewController: controller,
            place: MenuPlace(screen),
            factsSource: source,
            performer: performer,
        )
        return (host, performer, controller)
    }

    @Test
    func `Play on an album reads its songs, then plays them`() async throws {
        let source = FakeMenuFactsSource(
            quick: MenuFixtures.openingFacts(for: album),
            loadedLater: MenuFixtures.listFacts(),
        )
        let (host, performer, _) = makeHost(source: source)
        let request = host.makeRequest(album)
        let opened = source.quickFacts(for: request)
        let play = try #require(MenuFixtures.item(.play, in: MenuPlanner.plan(request, facts: opened)))

        host.perform(play, request: request, facts: opened)

        await waitUntil("the album played") { performer.calls.count == 1 }
        #expect(performer.calls == ["playList play t1,t2"])
        #expect(source.asyncLoads == [[.songs, .downloaded]])
    }

    @Test
    func `deleting an album asks with the number of its songs`() async throws {
        let source = FakeMenuFactsSource(
            quick: MenuFixtures.openingFacts(for: album),
            loadedLater: MenuFixtures.listFacts(),
        )
        let (host, performer, controller) = makeHost(source: source)
        try await withWindow(showing: controller) { _ in
            let swipe = try #require(host.trailingSwipe(album))
            let action = try #require(swipe.actions.first)
            #expect(action.title == String(localized: "Delete"))

            let request = host.makeRequest(album)
            let opened = source.quickFacts(for: request)
            let delete = try #require(MenuFixtures.item(.deleteFromLibrary, in: MenuPlanner.plan(request, facts: opened)))
            host.perform(delete, request: request, facts: opened)

            await waitUntil("the alert shows") { controller.presentedViewController is UIAlertController }
            let alert = try #require(controller.presentedViewController as? UIAlertController)
            #expect(alert.title == String(localized: "Delete from Library"))
            #expect(alert.message == "Delete \"25\" and its 2 songs? This cannot be undone.")
            #expect(alert.actions.map(\.title) == [String(localized: "Cancel"), String(localized: "Delete from Library")])
            controller.dismiss(animated: false)
            await waitUntil("the alert is gone") { controller.presentedViewController == nil }
            #expect(performer.calls.isEmpty)
        }
    }

    @Test
    func `a deferred pick acts on the facts it was shown with`() async throws {
        let extra = SongRef(trackID: "t3", title: "Water", artistName: "Adele", albumID: "al1")
        let source = FakeMenuFactsSource(
            quick: MenuFixtures.openingFacts(for: album),
            loadedLater: MenuFixtures.listFacts(serverTracks: [MenuFixtures.hello, extra], owners: [MenuFixtures.adele]),
        )
        let (host, performer, _) = makeHost(source: source)

        let actions = host.accessibilityActions(album)
        let downloadAll = try #require(actions.first { $0.name == String(localized: "Download All Songs") })
        _ = downloadAll.actionHandler?(downloadAll)

        await waitUntil("Download All Songs ran") { performer.calls.count == 1 }
        #expect(performer.calls == ["downloadAll t3 album al1"])
    }

    @Test
    func `VoiceOver offers an artist's Add to Playlist one playlist at a time (review-p3 H1)`() async throws {
        let adele = MenuSubject.artist(MenuFixtures.adele)
        let source = FakeMenuFactsSource(
            quick: MenuFixtures.openingFacts(for: adele),
            loadedLater: MenuFixtures.listFacts(),
        )
        let (host, performer, _) = makeHost(at: .artists, source: source)

        let names = host.accessibilityActions(adele).map(\.name)
        let addTo = String(localized: "Add to Playlist")
        #expect(names.contains(String(localized: "\(addTo): Mix")))
        #expect(names.contains(String(localized: "\(addTo): Road Trip")))
        #expect(!names.contains(addTo))

        // The pick reads the artist's songs, then adds them to that playlist.
        let roadTrip = try #require(host.accessibilityActions(adele).first {
            $0.name == String(localized: "\(addTo): Road Trip")
        })
        _ = roadTrip.actionHandler?(roadTrip)
        await waitUntil("Add to Playlist ran") { performer.calls.count == 1 }
        #expect(performer.calls == ["addToPlaylist t1,t2 \(MenuFixtures.roadTripID.uuidString)"])
    }

    @Test
    func `a deferred item that takes too long shows nothing`() async throws {
        let source = StalledMenuFactsSource(quick: MenuFixtures.openingFacts(for: album))
        let (host, performer, _) = makeHost(source: source)
        host.factsTimeout = .milliseconds(50)
        let recorder = ListDeferredRecorder()
        host.deferredFactory = { provider in
            recorder.providers.append(provider)
            return UIMenu(title: "placeholder", children: [])
        }

        _ = host.menu(for: album)
        // Download All Songs and Go to Artist wait for the server and
        // the library.
        #expect(recorder.providers.count == 2)
        for provider in recorder.providers {
            provider { recorder.opened.append($0) }
        }
        await waitUntil("both gave up") { recorder.opened.count == 2 }
        let nothingShown = recorder.opened.allSatisfy(\.isEmpty)
        #expect(nothingShown)

        // A pick that needs the songs does nothing either.
        let request = host.makeRequest(album)
        let opened = source.quickFacts(for: request)
        let play = try #require(MenuFixtures.item(.play, in: MenuPlanner.plan(request, facts: opened)))
        host.perform(play, request: request, facts: opened)
        try await Task.sleep(for: .milliseconds(300))
        #expect(performer.calls.isEmpty)
    }

    @Test
    func `a playlist row's menu is named by its playlist, not its index path (B12)`() {
        let (host, _, _) = makeHost(at: .playlists, source: FakeMenuFactsSource())
        let id = MenuFixtures.mixID
        let configuration = host.contextMenu(.playlist(id), rowKey: id.uuidString, previewProvider: { UIViewController() })

        #expect(!(configuration.identifier is IndexPath))
        #expect(PlaylistViewController.playlistID(of: configuration) == id)
    }

    @Test
    func `Rename shows on top of what is presented (B14)`() async throws {
        let environment = TestLibrarySandbox().makeEnvironment()
        let playlist = environment.playlistStore.createPlaylist(name: "Mix")
        let controller = UIViewController()
        let host = MenuHost(environment: environment, viewController: controller, place: MenuPlace(.sidebar))
        try await withWindow(showing: controller) { _ in
            let sheet = UIViewController()
            sheet.modalPresentationStyle = .formSheet
            controller.present(sheet, animated: false)
            await waitUntil("the sheet shows") { !sheet.isBeingPresented && sheet.view.window != nil }

            host.renamePlaylist(playlist.id)

            await waitUntil("the alert shows on the sheet") { sheet.presentedViewController is UIAlertController }
            let alert = try #require(sheet.presentedViewController as? UIAlertController)
            #expect(alert.title == String(localized: "Rename Playlist"))
            #expect(alert.textFields?.first?.text == "Mix")
            controller.dismiss(animated: false)
        }
    }

    @Test
    func `a playlist's menu reads its download state later, and offers no Download All without a server (review-p3 M1, M2)`() async {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        #expect(environment.apiClient.catalogServerKey == nil)
        let mix = environment.playlistStore.createPlaylist(name: "Mix", songs: [MenuFixtures.hello.playlistEntry])
        let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(.playlists))
        let source = LiveMenuFactsSource(environment: environment)
        let request = host.makeRequest(.playlist(mix.id))

        let opening = source.quickFacts(for: request)
        #expect(opening.listSongs.map(\.trackID) == ["t1"])
        #expect(!opening.loaded.contains(.downloaded))
        #expect(!opening.loaded.contains(.serverTracks))

        let later = await source.facts([.serverTracks], for: request)
        #expect(later.loaded.isSuperset(of: [.songs, .downloaded, .serverTracks]))
        #expect(later.serverTracks == nil)
        let plan = MenuPlanner.plan(request, facts: opening.merging(later))
        #expect(MenuFixtures.item(.downloadAll, in: plan) == nil)
        withExtendedLifetime(sandbox) {}
    }

    @Test
    func `Save as Playlist writes the album once under its name`() throws {
        let environment = TestLibrarySandbox().makeEnvironment()
        let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(.albums))
        let before = Set(environment.playlistStore.playlists.map(\.id))

        host.saveAsPlaylist([MenuFixtures.hello, MenuFixtures.skyfall], name: "25")

        let created = try #require(environment.playlistStore.playlists.first { !before.contains($0.id) })
        #expect(created.name == "25")
        #expect(created.songs.map(\.trackID) == ["t1", "t2"])
    }

    @Test
    func `Duplicate, Clear and Delete change the playlist the menu named`() throws {
        let environment = TestLibrarySandbox().makeEnvironment()
        let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(.playlists))
        let store = environment.playlistStore
        let mix = store.createPlaylist(name: "Mix", songs: [MenuFixtures.hello.playlistEntry, MenuFixtures.hello.playlistEntry])

        host.removeDuplicates(in: mix.id)
        #expect(store.playlist(for: mix.id)?.songs.count == 1)

        let before = Set(store.playlists.map(\.id))
        host.duplicatePlaylist(mix.id)
        let copy = try #require(store.playlists.first { !before.contains($0.id) })
        #expect(copy.songs.count == 1)

        host.clearPlaylist(mix.id)
        #expect(store.playlist(for: mix.id)?.songs.isEmpty == true)

        host.deletePlaylist(mix.id)
        #expect(store.playlist(for: mix.id) == nil)

        // Liked Songs is never deleted.
        host.deletePlaylist(Playlist.likedSongsPlaylistID)
        #expect(store.playlist(for: Playlist.likedSongsPlaylistID) != nil)
    }
}

/// Facts that never arrive.
@MainActor
private final class StalledMenuFactsSource: MenuFactsSource {
    let quick: MenuFacts

    init(quick: MenuFacts) {
        self.quick = quick
    }

    func quickFacts(for _: MenuRequest) -> MenuFacts {
        quick
    }

    func facts(_: Set<FactKind>, for _: MenuRequest) async -> MenuFacts {
        try? await Task.sleep(for: .seconds(60))
        return MenuFacts(loaded: [])
    }

    func queueHolds(_: String, at _: Int) -> Bool {
        true
    }
}

@MainActor
private final class ListDeferredRecorder {
    var providers: [MenuRenderer.DeferredProvider] = []
    var opened: [[UIMenuElement]] = []
}
