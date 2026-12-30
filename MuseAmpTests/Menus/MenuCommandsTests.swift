import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit
import UniformTypeIdentifiers

/// The Mac menu bar and the iPad keyboard shortcuts (`MenuCommands`).
@Suite(.serialized)
@MainActor
struct MenuCommandsTests {
    // MARK: Declared once

    @Test
    func `the menus list catalogue actions, each once`() {
        func actions(_ menu: MenuCommands.Menu) -> [[MenuActionID]] {
            MenuCommands.sections(of: menu).map { $0.map(\.action) }
        }
        #expect(actions(.file) == [[.newPlaylist, .importSongs, .importPlaylist]])
        #expect(actions(.song) == [[.like], [.addToPlaylist, .goToAlbum, .goToArtist]])
        #expect(actions(.controls) == [[.playPause, .nextTrack, .previousTrack], [.shuffleQueue]])
        #expect(actions(.edit) == [[.selectAll, .deleteFromLibrary]])

        let all = MenuCommands.entries.map(\.action)
        #expect(all.count == Set(all).count)
        for action in all {
            #expect(MenuCommands.entry(for: action)?.action == action)
        }
        // The Song menu is the playing song's own menu, in its order.
        let playingSong = MenuLayout.playingSong.flatMap(\.self)
        let song = actions(.song).flatMap(\.self)
        #expect(song == playingSong.filter(song.contains))
    }

    @Test
    func `keys are declared on their actions`() {
        let keys = Dictionary(uniqueKeysWithValues: MenuCatalogue.all.compactMap { action in
            action.key.map { (action.id, $0) }
        })
        #expect(keys == [
            .playPause: .space,
            .nextTrack: .commandRightArrow,
            .previousTrack: .commandLeftArrow,
            .newPlaylist: .command("n"),
            .importSongs: .command("o"),
            .selectAll: .command("a"),
            .deleteFromLibrary: .delete,
        ])
        // Every key is on a menu, so the shortcut list shows it.
        #expect(Set(keys.keys).isSubset(of: Set(MenuCommands.entries.map(\.action))))
    }

    @Test
    func `a key command takes its key, title and selector from the entry`() throws {
        let harness = CommandHarness(facts: Self.playing())
        func command(_ action: MenuActionID) throws -> UIKeyCommand {
            let entry = try #require(MenuCommands.entry(for: action))
            let state = harness.center.resolve(entry).state
            return try #require(MenuCommands.command(for: entry, state: state) as? UIKeyCommand)
        }
        func bareKey(_ action: MenuActionID) throws -> UIKeyCommand {
            try #require(harness.center.keyCommands().first {
                MenuCommandPayload(propertyList: $0.propertyList)?.action == action
            })
        }

        // The player's keys edit text, so the root offers them on their
        // own and the Controls items carry none (L1).
        #expect(harness.center.keyCommands().count == 3)
        for action in [MenuActionID.playPause, .nextTrack, .previousTrack] {
            let entry = try #require(MenuCommands.entry(for: action))
            let item = MenuCommands.command(for: entry, state: harness.center.resolve(entry).state)
            #expect(!(item is UIKeyCommand))
            #expect(item.action == MenuCommands.performSelector)
            #expect(item.propertyList as? String == action.rawValue)
        }

        let pause = try bareKey(.playPause)
        #expect(pause.input == " ")
        #expect(pause.modifierFlags.isEmpty)
        #expect(pause.title == String(localized: "Pause"))
        #expect(pause.discoverabilityTitle == String(localized: "Pause"))
        #expect(pause.wantsPriorityOverSystemBehavior)
        #expect(pause.action == MenuCommands.performSelector)
        #expect(MenuCommandPayload(propertyList: pause.propertyList) == MenuCommandPayload(action: .playPause, isKey: true))
        if #available(iOS 17.0, macCatalyst 17.0, *) {
            // Holding Space does not toggle again and again (L2).
            #expect(pause.repeatBehavior == .nonRepeatable)
        }

        let next = try bareKey(.nextTrack)
        #expect(next.input == UIKeyCommand.inputRightArrow)
        #expect(next.modifierFlags == .command)
        #expect(!next.wantsPriorityOverSystemBehavior)

        #expect(try bareKey(.previousTrack).input == UIKeyCommand.inputLeftArrow)
        #expect(try command(.newPlaylist).input == "n")
        #expect(try command(.importSongs).input == "o")

        // Edit's two keep the system's selectors.
        let selectAll = try command(.selectAll)
        #expect(selectAll.input == "a")
        #expect(selectAll.action == MenuCommands.selectAllSelector)
        let delete = try command(.deleteFromLibrary)
        #expect(delete.input == UIKeyCommand.inputDelete)
        #expect(delete.modifierFlags.isEmpty)
        #expect(delete.action == MenuCommands.deleteSelector)
        #expect(delete.title == String(localized: "Delete"))

        // Shuffle has no key: a plain command.
        let shuffle = try #require(MenuCommands.entry(for: .shuffleQueue))
        let shuffleCommand = MenuCommands.command(for: shuffle, state: harness.center.resolve(shuffle).state)
        #expect(!(shuffleCommand is UIKeyCommand))
        #expect(shuffleCommand.action == MenuCommands.performSelector)
    }

    // MARK: What is on

    @Test
    func `with nothing playing only File is on`() {
        let harness = CommandHarness(facts: MenuFixtures.facts())
        #expect(harness.enabled == [.newPlaylist, .importSongs, .importPlaylist])
        #expect(harness.state(.playPause)?.title == String(localized: "Play"))
        #expect(harness.state(.playPause)?.symbol == "play.fill")
        #expect(harness.state(.like)?.title == String(localized: "Like"))
    }

    @Test
    func `a playing song turns Controls and its Song menu on, titled as they are now`() {
        let harness = CommandHarness(facts: Self.playing())
        // Go to Artist waits for the song's credits.
        #expect(harness.enabled == [
            .newPlaylist, .importSongs, .importPlaylist,
            .like, .addToPlaylist, .goToAlbum,
            .playPause, .nextTrack, .previousTrack, .shuffleQueue,
        ])
        #expect(harness.state(.playPause)?.title == String(localized: "Pause"))
        #expect(harness.state(.playPause)?.symbol == "pause.fill")
        #expect(harness.state(.goToArtist)?.title == String(localized: "Go to Artist"))

        harness.setFacts(Self.playing(isPlaying: false, liked: true))
        #expect(harness.state(.playPause)?.title == String(localized: "Play"))
        #expect(harness.state(.like)?.title == String(localized: "Unlike"))
        #expect(harness.state(.like)?.symbol == "heart.slash")
    }

    @Test
    func `Next, Previous and Shuffle follow the player`() {
        var facts = Self.playing()
        facts.player.canGoNext = false
        facts.player.canGoPrevious = false
        facts.player.canShuffle = false
        let harness = CommandHarness(facts: facts)
        #expect(harness.state(.playPause)?.isEnabled == true)
        #expect(harness.state(.nextTrack)?.isEnabled == false)
        #expect(harness.state(.previousTrack)?.isEnabled == false)
        #expect(harness.state(.shuffleQueue)?.isEnabled == false)
    }

    @Test
    func `Go to Artist opens once the playing song's credits are read`() async throws {
        let harness = CommandHarness(
            facts: Self.playing(),
            loadedLater: MenuFixtures.facts(credits: [MenuFixtures.adele, MenuFixtures.ed]),
        )
        harness.center.start()
        await waitUntil("the credits are read") {
            harness.source.asyncLoads == [[.credits]] && harness.state(.goToArtist)?.isEnabled == true
        }
        #expect(harness.rebuilds >= 2)

        // Two artists: a submenu of picks, each naming its submenu.
        let entry = try #require(MenuCommands.entry(for: .goToArtist))
        let resolved = harness.center.resolve(entry)
        guard case let .submenu(submenu)? = resolved.node else {
            Issue.record("Go to Artist is not a submenu")
            return
        }
        let menu = MenuCommands.menu(for: submenu)
        let picks = menu.children.flatMap { ($0 as? UIMenu)?.children ?? [] }.compactMap { $0 as? UICommand }
        #expect(picks.map(\.title) == ["Adele", "Ed Sheeran"])
        let ed = try #require(MenuCommandPayload(propertyList: picks.last?.propertyList))
        #expect(ed == MenuCommandPayload(action: .goToArtist, parent: .goToArtist, choice: "artist:\(MenuFixtures.ed.key)"))
        #expect(harness.center.state(for: ed)?.isEnabled == true)

        harness.center.perform(ed)
        await waitUntil("the artist opens") { harness.performer.calls == ["goToArtist Ed Sheeran"] }

        // The playlists changed: the Song menu's Add to Playlist is built
        // again.
        let before = harness.rebuilds
        NotificationCenter.default.post(name: .playlistsDidChange, object: harness.host.environment.playlistStore)
        await waitUntil("the menu bar is built again") { harness.rebuilds == before + 1 }
    }

    @Test
    func `Select mode turns Edit on, as the selection's menu offers it`() {
        let harness = CommandHarness(facts: MenuFixtures.facts())
        func edit() -> [Bool?] {
            harness.setSelection(harness.page.selection)
            return [harness.state(.selectAll)?.isEnabled, harness.state(.deleteFromLibrary)?.isEnabled]
        }
        #expect(edit() == [false, false])
        harness.page.selection = .songs([])
        #expect(edit() == [true, false])
        harness.page.selection = .songs(Array(FakeSelectionPage.rows.prefix(2)))
        #expect(edit() == [true, true])
        harness.page.selection = .songs(FakeSelectionPage.rows)
        #expect(edit() == [false, true])
        #expect(harness.state(.selectAll)?.title == String(localized: "Select All"))
        #expect(harness.state(.deleteFromLibrary)?.title == String(localized: "Delete"))
        // Selected artists have no Delete, as their menu has none.
        harness.page.selection = .artists([MenuFixtures.adele])
        #expect(edit() == [true, false])
    }

    @Test
    func `a text field with focus keeps the keys that edit text`() throws {
        let harness = CommandHarness(facts: Self.playing())
        harness.page.selection = .songs(Array(FakeSelectionPage.rows.prefix(2)))
        #expect(harness.enabledKeys == [.playPause, .nextTrack, .previousTrack])
        harness.isEditingText = true
        // Space, ⌘← and ⌘→ type and move in the field; ⌘A and ⌫ go to it
        // through the system's own Select All and Delete. Clicked in the
        // Controls menu, Play/Pause, Next and Previous still work (L1).
        #expect(harness.enabled == [
            .newPlaylist, .importSongs, .importPlaylist,
            .like, .addToPlaylist, .goToAlbum,
            .playPause, .nextTrack, .previousTrack, .shuffleQueue,
        ])
        #expect(harness.enabledKeys.isEmpty)
        #expect(harness.center.canPerform(MenuCommands.selectAllSelector, sender: nil) == false)
        #expect(harness.center.canPerform(MenuCommands.deleteSelector, sender: nil) == false)
        // The key UIKit would send is off; the menu item is on.
        let space = try #require(harness.center.keyCommands().first)
        #expect(harness.center.canPerform(MenuCommands.performSelector, sender: space) == false)
        let entry = try #require(MenuCommands.entry(for: .playPause))
        let item = MenuCommands.command(for: entry, state: harness.center.resolve(entry).state)
        #expect(harness.center.canPerform(MenuCommands.performSelector, sender: item) == true)
    }

    @Test
    func `under a sheet only the player and Like work`() {
        let harness = CommandHarness(facts: Self.playing())
        harness.page.selection = .songs(Array(FakeSelectionPage.rows.prefix(2)))
        harness.isCovered = true
        #expect(harness.enabled == [.like, .playPause, .nextTrack, .previousTrack, .shuffleQueue])
        #expect(harness.enabledKeys == [.playPause, .nextTrack, .previousTrack])
    }

    @Test
    func `under the system's sheets the player's keys are off, its menu items on`() {
        // The Files picker's search and a share sheet are out of reach of
        // the text check, so Space must not toggle playback there (L3).
        let harness = CommandHarness(facts: Self.playing())
        harness.isCovered = true
        harness.isCoveredBySystem = true
        #expect(harness.enabledKeys.isEmpty)
        #expect(harness.enabled == [.like, .playPause, .nextTrack, .previousTrack, .shuffleQueue])
    }

    @Test
    func `alerts, the Files picker and share sheets are the system's, the app's pages are not`() {
        #expect(MenuCommands.isSystemController(UIAlertController(title: "t", message: nil, preferredStyle: .alert)))
        #expect(MenuCommands.isSystemController(UIDocumentPickerViewController(forOpeningContentTypes: [.audio])))
        #expect(MenuCommands.isSystemController(UIActivityViewController(activityItems: ["x"], applicationActivities: nil)))
        let page = SongLibraryViewController(environment: TestLibrarySandbox().makeEnvironment())
        #expect(!MenuCommands.isSystemController(page))
        #expect(!MenuCommands.isSystemController(UINavigationController(rootViewController: page)))
    }

    @Test
    func `the cover is found in a child's own presentation context`() async throws {
        // Search presents in its own context, so its alerts are not the
        // root's (L4).
        let root = UIViewController()
        let child = UIViewController()
        child.definesPresentationContext = true
        root.addChild(child)
        root.view.addSubview(child.view)
        child.didMove(toParent: root)
        try await withWindow(showing: root) { _ in
            #expect(MenuCommands.topPresentedController(in: root) == nil)
            let sheet = UIViewController()
            sheet.modalPresentationStyle = .currentContext
            child.present(sheet, animated: false)
            await waitUntil("the sheet is up") { child.presentedViewController === sheet }
            #expect(MenuCommands.topPresentedController(in: root) === sheet)
            // UIKit picks who presents the alert; it is on top either way.
            let alert = UIAlertController(title: "t", message: nil, preferredStyle: .alert)
            sheet.present(alert, animated: false)
            await waitUntil("the alert is up") { alert.presentingViewController != nil && !alert.isBeingPresented }
            #expect(MenuCommands.topPresentedController(in: root) === alert)
            alert.presentingViewController?.dismiss(animated: false)
            await waitUntil("the alert is gone") { alert.presentingViewController == nil }
            #expect(MenuCommands.topPresentedController(in: root) === sheet)
            child.dismiss(animated: false)
            await waitUntil("the sheet is gone") { MenuCommands.topPresentedController(in: root) == nil }
        }
    }

    @Test
    func `a held key is taken once, before the system drops repeats itself`() {
        let harness = CommandHarness(facts: Self.playing())
        let center = harness.center
        let space = MenuCommandPayload(action: .playPause, isKey: true)
        let next = MenuCommandPayload(action: .nextTrack, isKey: true)
        // iOS 17 and later send no repeats for a non-repeating command.
        #expect(!center.isKeyRepeat(space, now: 10, systemDropsRepeats: true))
        #expect(!center.isKeyRepeat(space, now: 10.05, systemDropsRepeats: true))
        // Before: repeats come closer together than the window (L2).
        #expect(!center.isKeyRepeat(space, now: 20, systemDropsRepeats: false))
        #expect(center.isKeyRepeat(space, now: 20.5, systemDropsRepeats: false))
        #expect(center.isKeyRepeat(space, now: 21.0, systemDropsRepeats: false))
        #expect(center.isKeyRepeat(space, now: 21.1, systemDropsRepeats: false))
        // Let go, pressed again.
        #expect(!center.isKeyRepeat(space, now: 23, systemDropsRepeats: false))
        // Another key is a new press; a menu click never is a repeat.
        #expect(!center.isKeyRepeat(next, now: 23.1, systemDropsRepeats: false))
        #expect(!center.isKeyRepeat(MenuCommandPayload(action: .nextTrack), now: 23.2, systemDropsRepeats: false))
    }

    // MARK: Responder chain

    @Test
    func `the responder chain asks the center, and validation retitles`() throws {
        let harness = CommandHarness(facts: Self.playing())
        let entry = try #require(MenuCommands.entry(for: .playPause))
        let command = try #require(MenuCommands.keyCommand(
            for: entry,
            state: MenuCommandState(title: "Play", symbol: "play.fill", isEnabled: false),
        ))
        command.attributes = .disabled
        #expect(harness.center.canPerform(MenuCommands.performSelector, sender: command) == true)

        harness.center.validate(command)
        #expect(command.title == String(localized: "Pause"))
        #expect(command.discoverabilityTitle == String(localized: "Pause"))
        #expect(!command.attributes.contains(.disabled))

        harness.setFacts(MenuFixtures.facts())
        #expect(harness.center.canPerform(MenuCommands.performSelector, sender: command) == false)
        harness.center.validate(command)
        #expect(command.title == String(localized: "Play"))
        #expect(command.attributes.contains(.disabled))

        // Not one of ours: the chain goes on.
        #expect(harness.center.canPerform(#selector(UIResponderStandardEditActions.copy(_:)), sender: nil) == nil)
        // Ours without a payload does nothing.
        #expect(harness.center.canPerform(MenuCommands.performSelector, sender: nil) == false)
        // The Mac menu bar asks with its own item, not the command.
        #expect(harness.center.canPerform(MenuCommands.performSelector, sender: NSObject()) == true)
    }

    // MARK: Performing

    @Test
    func `a command performs its action once, through the host`() async {
        let harness = CommandHarness(facts: Self.playing())
        let steps: [(MenuCommandPayload, String)] = [
            (MenuCommandPayload(action: .playPause), "togglePlayPause"),
            (MenuCommandPayload(action: .nextTrack), "skipToNextSong"),
            (MenuCommandPayload(action: .previousTrack), "skipToPreviousSong"),
            (MenuCommandPayload(action: .shuffleQueue), "shuffleUpcomingSongs"),
            (MenuCommandPayload(action: .like), "toggleLike t1"),
            (MenuCommandPayload(action: .goToAlbum), "goToAlbum al1"),
            (MenuCommandPayload(action: .importSongs), "importSongs"),
            (MenuCommandPayload(action: .importPlaylist), "importPlaylist"),
            // File's New Playlist… makes an empty one; the one in Add to
            // Playlist > takes the playing song.
            (MenuCommandPayload(action: .newPlaylist), "createPlaylist"),
            (MenuCommandPayload(action: .playPause, isKey: true), "togglePlayPause"),
            (MenuCommandPayload(action: .newPlaylist, parent: .addToPlaylist), "addToNewPlaylist t1 named "),
            (
                MenuCommandPayload(
                    action: .addToPlaylist,
                    parent: .addToPlaylist,
                    choice: "playlist:\(MenuFixtures.mixID.uuidString)",
                ),
                "addToPlaylist t1 \(MenuFixtures.mixID.uuidString)",
            ),
        ]
        var expected: [String] = []
        for (payload, call) in steps {
            harness.center.perform(payload)
            expected.append(call)
            await waitUntil("\(payload.action.rawValue) ran") { harness.performer.calls == expected }
        }
        #expect(harness.page.performer.calls.isEmpty)
    }

    @Test
    func `a command that is off performs nothing`() async {
        let harness = CommandHarness(facts: MenuFixtures.facts())
        harness.center.perform(MenuCommandPayload(action: .playPause))
        harness.center.perform(MenuCommandPayload(action: .like))
        harness.center.perform(MenuCommandPayload(action: .selectAll))
        harness.center.perform(MenuCommandPayload(action: .deleteFromLibrary))
        // A pick that is not in the plan.
        harness.setFacts(Self.playing())
        harness.center.perform(MenuCommandPayload(action: .goToArtist, parent: .goToArtist, choice: "artist:nobody"))
        await Task.yield()
        await Task.yield()
        #expect(harness.performer.calls.isEmpty)
        #expect(harness.page.performer.calls.isEmpty)
    }

    @Test
    func `Select All and Delete are the page's own items, through the page's host`() async throws {
        let harness = CommandHarness(facts: MenuFixtures.facts())
        harness.page.selection = .songs(Array(FakeSelectionPage.rows.prefix(2)))
        #expect(harness.center.canPerform(MenuCommands.selectAllSelector, sender: nil) == true)
        harness.center.performEdit(MenuCommands.selectAllSelector)
        // One path (review-p4 M1): the catalogue's Select All, which the
        // page's handler carries out.
        await waitUntil("Select All ran") { !harness.page.performer.calls.isEmpty }
        #expect(harness.page.performer.calls == ["pageCommand selectAll"])
        #expect(harness.performer.calls.isEmpty)

        // Delete is the selection's red item, planned by the page's host
        // in its place: Delete from Library for songs, Delete Playlists
        // for playlists.
        let delete = try #require(MenuCommands.entry(for: .deleteFromLibrary))
        let songs = try #require(harness.center.plan(delete))
        #expect(songs.host === harness.page.menus)
        #expect(songs.request.place.isSelecting)
        #expect(songs.request.subject == .selection(.songs(Array(FakeSelectionPage.rows.prefix(2)))))
        guard case let .item(songItem)? = songs.node else {
            Issue.record("Delete is not planned for the songs")
            return
        }
        #expect(songItem.action == .deleteFromLibrary)
        #expect(songItem.confirms)

        harness.setSelection(.playlists([MenuFixtures.likedID, MenuFixtures.mixID]))
        let playlists = try #require(harness.center.plan(delete))
        guard case let .item(playlistItem)? = playlists.node else {
            Issue.record("Delete is not planned for the playlists")
            return
        }
        #expect(playlistItem.action == .deletePlaylist)
        #expect(MenuCommands.item(for: MenuCommandPayload(action: .deleteFromLibrary), in: playlists.node) == playlistItem)
        #expect(harness.state(.deleteFromLibrary)?.title == String(localized: "Delete"))
        // Liked Songs alone has nothing to delete (B6).
        harness.setSelection(.playlists([MenuFixtures.likedID]))
        #expect(harness.state(.deleteFromLibrary)?.isEnabled == false)
    }

    /// Edit › Select All, then Delete, on the Playlists page in Select
    /// mode: the alert counts the playlists it deletes, and Liked Songs
    /// stays with its songs (review-p4 M1, B6).
    @Test
    func `Select All and Delete on Playlists keep Liked Songs and its songs`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let store = environment.playlistStore
        _ = store.like([MenuFixtures.hello.playlistEntry, MenuFixtures.skyfall.playlistEntry])
        let mix = store.createPlaylist(name: "Mix", songs: [MenuFixtures.hello.playlistEntry])
        let roadTrip = store.createPlaylist(name: "Road Trip")
        let liked = Playlist.likedSongsPlaylistID
        let likedSongs = try #require(store.playlist(for: liked)?.songs)
        #expect(likedSongs.map(\.trackID) == [MenuFixtures.hello.trackID, MenuFixtures.skyfall.trackID])

        let page = PlaylistViewController(environment: environment)
        let navigation = UINavigationController(rootViewController: page)
        // The window's center, finding the page as the root finds it.
        let center = MenuCommandCenter(
            host: MenuHost(environment: environment, viewController: navigation, place: MenuPlace(.nowPlaying)),
            context: { MenuCommandContext() },
            selectionPage: { page },
        )
        center.onNeedsRebuild = {}
        try await withWindow(showing: navigation) { window in
            window.layoutIfNeeded()
            await waitUntil("the three playlists are listed") { page.menuPageFact.itemCount == 3 }
            // Outside Select mode Edit is off.
            #expect(center.canPerform(MenuCommands.selectAllSelector, sender: nil) == false)
            #expect(center.canPerform(MenuCommands.deleteSelector, sender: nil) == false)

            page.performPageCommand(.select)
            #expect(center.canPerform(MenuCommands.selectAllSelector, sender: nil) == true)
            #expect(center.canPerform(MenuCommands.deleteSelector, sender: nil) == false)

            center.performEdit(MenuCommands.selectAllSelector)
            await waitUntil("every playlist is selected") { page.currentSelection()?.count == 3 }
            guard case let .playlists(selected)? = page.currentSelection() else {
                Issue.record("the page selected no playlists")
                return
            }
            #expect(Set(selected) == [liked, mix.id, roadTrip.id])
            #expect(center.canPerform(MenuCommands.selectAllSelector, sender: nil) == false)
            #expect(center.canPerform(MenuCommands.deleteSelector, sender: nil) == true)

            center.performEdit(MenuCommands.deleteSelector)
            await waitUntil("the alert shows") { navigation.presentedViewController is UIAlertController }
            let alert = try #require(navigation.presentedViewController as? UIAlertController)
            #expect(alert.title == String(localized: "Delete Playlists"))
            // Two, not three: Liked Songs is not counted.
            #expect(alert.message == "Delete 2 playlists? Liked Songs stays. This cannot be undone.")
            await tap(String(localized: "Delete Playlists"), in: alert)

            await waitUntil("the two playlists are deleted") { store.playlists.map(\.id) == [liked] }
            #expect(store.playlist(for: liked)?.songs == likedSongs)
            await waitUntil("Select mode ends") { !page.isEditing }
            #expect(center.canPerform(MenuCommands.deleteSelector, sender: nil) == false)
        }
        withExtendedLifetime(sandbox) {}
    }

    @Test
    func `File's New Playlist asks for a name and adds nothing (review-p7 H1)`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controller = UIViewController()
        // The real host: no recording performer, the app's facts.
        let host = MenuHost(environment: environment, viewController: controller, place: MenuPlace(.nowPlaying))
        let center = MenuCommandCenter(host: host) { MenuCommandContext() }
        center.onNeedsRebuild = {}
        let before = Set(environment.playlistStore.playlists.map(\.id))
        try await withWindow(showing: controller) { window in
            window.makeKey()
            #expect(center.state(for: MenuCommandPayload(action: .newPlaylist))?.isEnabled == true)

            center.perform(MenuCommandPayload(action: .newPlaylist))

            await waitUntil("the name prompt shows") { controller.presentedViewController is UIAlertController }
            let alert = try #require(controller.presentedViewController as? UIAlertController)
            #expect(alert.title == String(localized: "New Playlist"))
            #expect(alert.textFields?.count == 1)
            // No failure message ("New Playlist…", no playable songs).
            #expect(!Self.showsIndicator(in: window))

            alert.textFields?.first?.text = "Road Trip"
            await tap(String(localized: "Done"), in: alert)
            await waitUntil("the playlist is made") {
                environment.playlistStore.playlists.contains { $0.name == "Road Trip" }
            }
            let made = environment.playlistStore.playlists.filter { !before.contains($0.id) }
            #expect(made.map(\.name) == ["Road Trip"])
            #expect(made.first?.songs.isEmpty == true)
            // And no "Added 0 Songs" message after it.
            await Task.yield()
            #expect(!Self.showsIndicator(in: window))
        }
        withExtendedLifetime(sandbox) {}
    }

    @Test
    func `checking the Song menu reads the facts a fixed number of times (review-p7 M2)`() throws {
        var facts = Self.playing()
        facts.playlists += (0 ..< 50).map { index in
            MenuPlaylistFact(id: UUID(), name: "List \(index)", isLiked: false)
        }
        let harness = CommandHarness(facts: facts)
        let reads = harness.source.quickReads

        let resolve: (MenuCommands.Entry) -> (node: MenuPlanNode?, state: MenuCommandState) = {
            harness.center.resolve($0)
        }
        let commands = MenuCommands.children(of: .song, resolve: resolve).flatMap(Self.commands(in:))
        // Like, Go to Album and every Add to Playlist pick (Go to Artist
        // waits for credits).
        #expect(commands.count >= 52)
        for command in commands {
            _ = harness.center.canPerform(command.action, sender: command)
            harness.center.validate(command)
        }
        for command in harness.center.keyCommands() {
            harness.center.validate(command)
        }
        // The player once and the playing song once, not twice per pick.
        #expect(harness.source.quickReads - reads <= 2)
        let pick = try #require(commands.first { $0.title == "List 49" })
        #expect(!pick.attributes.contains(.disabled))

        // The Song menu asks nothing that needs the library or the files.
        let request = try #require(MenuCommands.request(for: .playingSong, playingSong: MenuFixtures.hello))
        #expect(request.leavesOut == [.downloaded, .repairable])
    }

    @Test
    func `a quick read leaves out what the request does not need, likes included`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        _ = environment.playlistStore.like([MenuFixtures.hello.playlistEntry])
        let source = LiveMenuFactsSource(environment: environment)
        let request = try #require(MenuCommands.request(for: .playingSong, playingSong: MenuFixtures.hello))

        let facts = source.quickFacts(for: request)
        #expect(!facts.loaded.contains(.downloaded))
        #expect(facts.loaded.contains(.liked))
        #expect(facts.likedTrackIDs == [MenuFixtures.hello.trackID])

        let full = source.quickFacts(for: MenuRequest(subject: .song(MenuFixtures.hello), place: MenuPlace(.nowPlaying)))
        #expect(full.loaded.contains(.downloaded))
        #expect(full.likedTrackIDs == [MenuFixtures.hello.trackID])
        withExtendedLifetime(sandbox) {}
    }

    @Test
    func `plans last one turn and go when the playlists change`() async {
        let harness = CommandHarness(facts: Self.playing())
        harness.center.start()
        _ = harness.state(.like)
        let reads = harness.source.quickReads
        _ = harness.state(.like)
        _ = harness.state(.addToPlaylist)
        #expect(harness.source.quickReads == reads)

        // The next turn reads again.
        await waitUntil("the next turn reads again") {
            _ = harness.state(.like)
            return harness.source.quickReads > reads
        }

        // A playlist change drops the plans at once.
        let rebuilds = harness.rebuilds
        NotificationCenter.default.post(name: .playlistsDidChange, object: harness.host.environment.playlistStore)
        await waitUntil("the menu bar is built again") { harness.rebuilds > rebuilds }
        let now = harness.source.quickReads
        _ = harness.state(.like)
        _ = harness.state(.like)
        #expect(harness.source.quickReads == now + 2)
    }

    @Test
    func `the player's verbs reach the player`() async throws {
        let player = try await PlaybackHarness.playing(trackCount: 3)
        let controller = player.controller
        let host = MenuHost(
            environment: TestLibrarySandbox().makeEnvironment(),
            viewController: UIViewController(),
            place: MenuPlace(.nowPlaying),
            playbackController: controller,
        )
        let fact = MenuPlayerFact(controller.latestSnapshot)
        #expect(fact.song?.trackID == "track-0")
        #expect(fact.isPlaying)
        #expect(fact.canGoNext)
        #expect(fact.canShuffle)

        host.skipToNextSong()
        try await waitUntil(controller.latestSnapshot.currentTrack?.id == "track-1")
        host.skipToPreviousSong()
        try await waitUntil(controller.latestSnapshot.currentTrack?.id == "track-0")
        host.togglePlayPause()
        try await waitUntil(!MenuPlayerFact(controller.latestSnapshot).isPlaying)
        host.togglePlayPause()
        try await waitUntil(MenuPlayerFact(controller.latestSnapshot).isPlaying)

        let upcoming = Set(controller.latestSnapshot.upcoming.map(\.id))
        await host.shuffleUpcomingSongs()
        #expect(Set(controller.latestSnapshot.upcoming.map(\.id)) == upcoming)
        #expect(controller.latestSnapshot.currentTrack?.id == "track-0")
    }

    // MARK: Building

    @Test
    func `Controls and Song are built from the plan`() throws {
        let harness = CommandHarness(facts: Self.playing())
        let resolve: (MenuCommands.Entry) -> (node: MenuPlanNode?, state: MenuCommandState) = {
            harness.center.resolve($0)
        }

        let controls = MenuCommands.children(of: .controls, resolve: resolve).compactMap { $0 as? UIMenu }
        #expect(controls.map { $0.children.compactMap { ($0 as? UICommand)?.title } } == [
            [String(localized: "Pause"), String(localized: "Next"), String(localized: "Previous")],
            [String(localized: "Shuffle")],
        ])

        let song = MenuCommands.children(of: .song, resolve: resolve).compactMap { $0 as? UIMenu }
        #expect(song.count == 2)
        let addToPlaylist = try #require(song.last?.children.first as? UIMenu)
        #expect(addToPlaylist.title == String(localized: "Add to Playlist"))
        let picks = commandTitles(in: addToPlaylist)
        #expect(picks.contains("Mix"))
        #expect(picks.contains(String(localized: "New Playlist…")))
    }

    @Test
    func `Select All and Delete take the system's places in Edit`() {
        let cut = UICommand(title: "Cut", action: #selector(UIResponderStandardEditActions.cut(_:)))
        let systemSelectAll = UIKeyCommand(
            title: "Select All",
            action: MenuCommands.selectAllSelector,
            input: "a",
            modifierFlags: .command,
        )
        let ours = [
            UIKeyCommand(title: "Select All", action: MenuCommands.selectAllSelector, input: "a", modifierFlags: .command),
            UIKeyCommand(title: "Delete", action: MenuCommands.deleteSelector, input: UIKeyCommand.inputDelete, modifierFlags: []),
        ]
        let children = MenuCommands.editChildren([cut, systemSelectAll], replacingWith: ours)
        #expect(children.count == 3)
        #expect(children[0] === cut)
        #expect(children[1] === ours[0])
        // The system had no Delete: ours goes last.
        #expect(children[2] === ours[1])
    }

    @Test
    func `a payload names its action, and a pick its submenu and choice`() {
        let plain = MenuCommandPayload(action: .playPause)
        #expect(plain.propertyList as? String == "playPause")
        #expect(MenuCommandPayload(propertyList: plain.propertyList) == plain)

        let pick = MenuCommandPayload(action: .addToPlaylist, parent: .addToPlaylist, choice: "playlist:x")
        #expect(pick.propertyList as? [String: String] == ["action": "addToPlaylist", "parent": "addToPlaylist", "choice": "playlist:x"])
        #expect(MenuCommandPayload(propertyList: pick.propertyList) == pick)

        #expect(MenuCommandPayload(propertyList: "notAnAction") == nil)
        #expect(MenuCommandPayload(propertyList: nil) == nil)
        #expect(MenuCommandPayload.choiceID(for: .artist(MenuFixtures.adele)) == "artist:\(MenuFixtures.adele.key)")
        #expect(MenuCommandPayload.choiceID(for: .none) == nil)
        #expect(MenuCommandPayload.choiceID(for: .number(25)) == "number:25")
        #expect(MenuCommandPayload.choiceID(for: .page(.selectAll)) == "page:selectAll")
    }

    @Test
    func `text fields and editable text views count as typing`() {
        #expect(MenuCommands.isTextEntry(UITextField()))
        #expect(MenuCommands.isTextEntry(UISearchTextField()))
        let readOnly = UITextView()
        readOnly.isEditable = false
        #expect(!MenuCommands.isTextEntry(readOnly))
        #expect(MenuCommands.isTextEntry(UITextView()))
        #expect(!MenuCommands.isTextEntry(UITableView()))
        #expect(!MenuCommands.isTextEntry(nil))
    }

    /// The titles are the catalogue's keys, so this runs in English.
    @Test(.enabled(if: Bundle.main.preferredLocalizations.first == "en"))
    func `every menu and command title is translated`() throws {
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let chinese = try #require(Bundle(path: path))
        let missing = "\u{1}missing"
        var titles = Set(MenuCommands.Menu.allCases.map(MenuCommands.title(of:)))
        for facts in [MenuFixtures.facts(), Self.playing(), Self.playing(isPlaying: false, liked: true)] {
            let harness = CommandHarness(facts: facts)
            for entry in MenuCommands.entries {
                if let state = harness.center.state(for: MenuCommandPayload(action: entry.action)) {
                    titles.insert(state.title)
                }
            }
        }
        for title in titles {
            let translated = chinese.localizedString(forKey: title, value: missing, table: nil)
            #expect(translated != missing && translated != title, "\(title) has no Chinese title")
        }
    }

    // MARK: Fixtures

    /// `hello` playing (or paused), with a song before it and two after.
    static func playing(isPlaying: Bool = true, liked: Bool = false) -> MenuFacts {
        var facts = MenuFixtures.facts(liked: liked)
        facts.player = MenuPlayerFact(
            song: MenuFixtures.hello,
            isPlaying: isPlaying,
            canGoNext: true,
            canGoPrevious: true,
            canShuffle: true,
        )
        return facts
    }

    static func commands(in element: UIMenuElement) -> [UICommand] {
        if let menu = element as? UIMenu {
            return menu.children.flatMap(commands(in:))
        }
        return (element as? UICommand).map { [$0] } ?? []
    }

    static func showsIndicator(in window: UIWindow) -> Bool {
        window.subviews.contains { String(describing: type(of: $0)).contains("SPIndicator") }
    }

    private func commandTitles(in menu: UIMenu) -> [String] {
        menu.children.flatMap { element -> [String] in
            if let section = element as? UIMenu {
                return commandTitles(in: section)
            }
            return (element as? UICommand).map { [$0.title] } ?? []
        }
    }
}

/// A list of five songs that may be in Select mode, with its own host, as
/// the Edit menu reaches it.
@MainActor
private final class FakeSelectionPage: MenuSelectionCommandTarget {
    static let rows = (1 ... 5).map { number in
        MenuFixtures.libraryRow(SongRef(trackID: "row\(number)", title: "Row \(number)", artistName: "Adele", albumID: "al1", albumTitle: "25"))
    }

    let performer = RecordingMenuPerformer()
    let menus: MenuHost
    /// Nil outside Select mode.
    var selection: MenuSelection?

    init(environment: AppEnvironment) {
        var facts = MenuFixtures.facts()
        facts.page = MenuPageFact(itemCount: Self.rows.count)
        menus = MenuHost(
            environment: environment,
            viewController: UIViewController(),
            place: MenuPlace(.songs(artistKey: nil), isSelecting: true),
            factsSource: FakeMenuFactsSource(quick: facts),
            performer: performer,
        )
    }

    func currentSelection() -> MenuSelection? {
        selection
    }
}

/// A window's command center on fixed facts, a recording performer and a
/// page that may be in Select mode.
@MainActor
private final class CommandHarness {
    let sandbox = TestLibrarySandbox()
    let performer = RecordingMenuPerformer()
    let source: FakeMenuFactsSource
    let page: FakeSelectionPage
    let host: MenuHost
    var isEditingText = false
    var isCovered = false
    var isCoveredBySystem = false
    private(set) var rebuilds = 0

    lazy var center: MenuCommandCenter = {
        let center = MenuCommandCenter(
            host: host,
            context: { [unowned self] in
                MenuCommandContext(
                    isEditingText: isEditingText,
                    isCovered: isCovered,
                    isCoveredBySystem: isCoveredBySystem,
                )
            },
            selectionPage: { [unowned self] in page },
        )
        center.onNeedsRebuild = { [unowned self] in rebuilds += 1 }
        return center
    }()

    init(facts: MenuFacts, loadedLater: MenuFacts = MenuFacts(loaded: [])) {
        source = FakeMenuFactsSource(quick: facts, loadedLater: loadedLater)
        let environment = sandbox.makeEnvironment()
        page = FakeSelectionPage(environment: environment)
        host = MenuHost(
            environment: environment,
            viewController: UIViewController(),
            place: MenuPlace(.nowPlaying),
            factsSource: source,
            performer: performer,
        )
    }

    func state(_ action: MenuActionID) -> MenuCommandState? {
        center.state(for: MenuCommandPayload(action: action))
    }

    /// New facts: this turn's plans are dropped, as a player or playlist
    /// change drops them in the app.
    func setFacts(_ facts: MenuFacts) {
        source.quick = facts
        center.dropPlans()
    }

    /// A new selection: this turn's plans are dropped, as the page's next
    /// turn would.
    func setSelection(_ selection: MenuSelection?) {
        page.selection = selection
        center.dropPlans()
    }

    /// The menu bar's commands that are on now, in menu order.
    var enabled: [MenuActionID] {
        MenuCommands.entries.map(\.action).filter { state($0)?.isEnabled == true }
    }

    /// The player's bare keys that are on now.
    var enabledKeys: [MenuActionID] {
        center.keyCommands().compactMap { MenuCommandPayload(propertyList: $0.propertyList) }
            .filter { center.state(for: $0)?.isEnabled == true }
            .map(\.action)
    }
}
