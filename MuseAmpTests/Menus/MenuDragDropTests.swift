//
//  MenuDragDropTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit
import UniformTypeIdentifiers

/// Drag and drop through the host (plan §7, §2.10 #7): what a drag carries,
/// what each target proposes, and what a drop does.
@Suite(.serialized)
@MainActor
struct MenuDragDropTests {
    private let sandbox = TestLibrarySandbox()

    private func makeHost(
        at screen: MenuPlace.Screen = .playlists,
        listSongs: [SongRef] = [MenuFixtures.hello, MenuFixtures.skyfall],
    ) -> (MenuHost, RecordingDropPerformer, FakeMenuFactsSource) {
        let source = FakeMenuFactsSource(loadedLater: MenuFixtures.listFacts(songs: listSongs))
        let host = MenuHost(
            environment: sandbox.makeEnvironment(),
            viewController: UIViewController(),
            place: MenuPlace(screen),
            factsSource: source,
        )
        let performer = RecordingDropPerformer()
        host.dropPerformerOverride = performer
        return (host, performer, source)
    }

    private static let mix = MenuFixtures.mixID
    private static let roadTrip = MenuFixtures.roadTripID

    // MARK: - Drag items

    @Test
    func `a song with a file drags as itself, its file "Artist - Title.ext" and text`() async throws {
        let (host, _, _) = makeHost()
        var song = MenuFixtures.hello
        song.relativePath = "al1/t1.m4a"

        let items = host.dragItems(for: .song(song))

        let item = try #require(items.first)
        #expect(items.count == 1)
        #expect(item.localObject as? MenuSubject == .song(song))
        let provider = item.itemProvider
        #expect(provider.suggestedName == "Adele - Hello.m4a")
        #expect(provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier))
        #expect(await Self.text(of: provider) == "Hello — Adele")
    }

    @Test
    func `a song without a file drags as text only`() async throws {
        let (host, _, _) = makeHost()

        let item = try #require(host.dragItems(for: .song(MenuFixtures.skyfall)).first)

        #expect(item.localObject as? MenuSubject == .song(MenuFixtures.skyfall))
        #expect(!item.itemProvider.hasItemConformingToTypeIdentifier(UTType.audio.identifier))
        #expect(await Self.text(of: item.itemProvider) == "Skyfall — Adele")
    }

    @Test
    func `albums and artists drag as text, a lyric line as its song`() async throws {
        let (host, _, _) = makeHost()

        let album = try #require(host.dragItems(for: .album(MenuFixtures.album25)).first)
        let artist = try #require(host.dragItems(for: .artist(MenuFixtures.adele)).first)
        let line = LyricLineRef(song: MenuFixtures.skyfall, time: 12, text: "This is the end")
        let lyric = try #require(host.dragItems(for: .lyricLine(line)).first)

        #expect(album.localObject as? MenuSubject == .album(MenuFixtures.album25))
        #expect(await Self.text(of: album.itemProvider) == "25 — Adele")
        #expect(artist.localObject as? MenuSubject == .artist(MenuFixtures.adele))
        #expect(await Self.text(of: artist.itemProvider) == "Adele")
        #expect(lyric.localObject as? MenuSubject == .song(MenuFixtures.skyfall))
    }

    @Test
    func `a playlist drags as a .musiclist file of its songs`() async throws {
        let (host, _, _) = makeHost()
        let store = host.environment.playlistStore
        let playlist = store.createPlaylist(name: "Road Trip", songs: [MenuFixtures.hello.playlistEntry])

        let item = try #require(host.dragItems(for: .playlist(playlist.id)).first)

        #expect(item.localObject as? MenuSubject == .playlist(playlist.id))
        let provider = item.itemProvider
        #expect(provider.suggestedName == "Road Trip.musiclist")
        #expect(provider.registeredTypeIdentifiers.contains(PlaylistTransferFileType.identifier))
        let data = try #require(await Self.fileData(of: provider, type: PlaylistTransferFileType.identifier))
        let document = try PlaylistTransferDocument.decoded(from: data)
        #expect(document.name == "Road Trip")
        #expect(document.songs.map(\.trackID) == ["t1"])
        #expect(await Self.text(of: provider) == "Road Trip")
    }

    @Test
    func `a dragged playlist's old .musiclist files are swept on a later drag`() throws {
        let folder = MenuHost.playlistDragDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        MenuHost.sweepPlaylistDragFiles(now: Date())
        #expect(FileManager.default.fileExists(atPath: folder.path))

        MenuHost.sweepPlaylistDragFiles(now: Date().addingTimeInterval(7200))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test
    func `a drag of a chosen row carries every chosen row, once each`() {
        let (host, _, _) = makeHost()
        let hello = MenuSubject.song(MenuFixtures.hello)
        let skyfall = MenuSubject.song(MenuFixtures.skyfall)
        let other = MenuSubject.album(MenuFixtures.album25)

        let chosen = host.dragItems(for: skyfall, selection: [hello, skyfall])
        let notChosen = host.dragItems(for: other, selection: [hello, skyfall])
        let selection = host.dragItems(for: .selection(.albums([MenuFixtures.album25, MenuFixtures.serverAlbum])))

        #expect(chosen.compactMap { $0.localObject as? MenuSubject } == [hello, skyfall])
        #expect(notChosen.compactMap { $0.localObject as? MenuSubject } == [other])
        #expect(selection.compactMap { $0.localObject as? MenuSubject } == [
            .album(MenuFixtures.album25), .album(MenuFixtures.serverAlbum),
        ])
    }

    @Test
    func `a playlist row is dragged once even when its song changed in between`() {
        let (host, _, _) = makeHost()
        var row = MenuFixtures.hello
        row.entryID = "e1"
        var refreshed = row
        refreshed.artworkURL = "https://example.com/new-cover.jpg"
        var twin = row
        twin.entryID = "e2"

        let items = host.dragItems(for: .song(row), selection: [.song(row), .song(refreshed), .song(twin)])

        #expect(items.compactMap { $0.localObject as? MenuSubject } == [.song(row), .song(twin)])
    }

    // MARK: - Proposals

    @Test
    func `playlists take songs, lists and files; albums and artists refuse`() {
        let songs: [MenuDropItem] = [.subject(.song(MenuFixtures.hello))]
        let lists: [MenuDropItem] = [
            .subject(.album(MenuFixtures.album25)), .subject(.artist(MenuFixtures.adele)), .subject(.playlist(Self.roadTrip)),
        ]
        let files: [MenuDropItem] = [.audioFile, .folder, .playlistFile]

        for items in [songs, lists, files] {
            #expect(MenuDragDrop.operation(for: items, onto: .playlist(Self.mix)) == .copy)
            #expect(MenuDragDrop.operation(for: items, onto: .playlistPage(Self.mix, index: 0)) == .copy)
        }
        // A playlist over its own row does nothing.
        #expect(MenuDragDrop.operation(for: [.subject(.playlist(Self.mix))], onto: .playlist(Self.mix)) == .cancel)
        // The page's own rows move; a list's own rows go into a playlist
        // row and show no sign anywhere else.
        #expect(MenuDragDrop.operation(for: songs, onto: .playlistPage(Self.mix, index: 2), isOwnDrag: true) == .move)
        #expect(MenuDragDrop.operation(for: songs, onto: .playlist(Self.mix), isOwnDrag: true) == .copy)
        #expect(MenuDragDrop.operation(for: songs, onto: .refusing, isOwnDrag: true) == .cancel)
        #expect(MenuDragDrop.operation(for: [.subject(.playlist(Self.mix))], onto: .library, isOwnDrag: true) == .cancel)
        // Albums and artists take nothing from the app, but files import.
        #expect(MenuDragDrop.operation(for: songs, onto: .refusing) == .forbidden)
        #expect(MenuDragDrop.operation(for: lists, onto: .refusing) == .forbidden)
        #expect(MenuDragDrop.operation(for: [.audioFile], onto: .refusing) == .copy)
        // The library lists and the window import files only.
        #expect(MenuDragDrop.operation(for: files, onto: .library) == .copy)
        #expect(MenuDragDrop.operation(for: songs, onto: .library) == .cancel)
        #expect(MenuDragDrop.operation(for: [.unsupported], onto: .playlist(Self.mix)) == .cancel)
        #expect(MenuDragDrop.operation(for: [], onto: .playlist(Self.mix)) == .cancel)
    }

    @Test
    func `table proposals go into a playlist row and between the page's rows`() {
        let (host, _, _) = makeHost()
        let album = host.dragItems(for: .album(MenuFixtures.album25))
        let audio = [UIDragItem(itemProvider: Self.fileProvider(type: UTType.mp3.identifier, name: "a.mp3"))]
        let musiclist = [UIDragItem(itemProvider: Self.fileProvider(type: PlaylistTransferFileType.identifier, name: "Mix.musiclist"))]

        #expect(MenuHost.dropItems(audio) == [.audioFile])
        #expect(MenuHost.dropItems(musiclist) == [.playlistFile])
        #expect(MenuHost.canHandleDrop(album) && MenuHost.canHandleDrop(audio))

        let row = host.tableDropProposal(album, onto: .playlist(Self.mix))
        #expect(row.operation == .copy)
        #expect(row.intent == .insertIntoDestinationIndexPath)

        let page = host.tableDropProposal(audio, onto: .playlistPage(Self.mix, index: 1))
        #expect(page.operation == .copy)
        #expect(page.intent == .insertAtDestinationIndexPath)

        let reorder = host.tableDropProposal(album, onto: .playlistPage(Self.mix, index: 1), isOwnDrag: true)
        #expect(reorder.operation == .move)
        #expect(reorder.intent == .insertAtDestinationIndexPath)

        // A drag over the page it started on shows no sign.
        #expect(host.tableDropProposal(album, onto: .refusing, isOwnDrag: true).operation == .cancel)
        #expect(host.tableDropProposal(album, onto: .library, isOwnDrag: true).operation == .cancel)

        #expect(host.tableDropProposal(album, onto: .refusing).operation == .forbidden)
        #expect(host.tableDropProposal(musiclist, onto: .library).operation == .copy)
        #expect(host.collectionDropProposal(album, onto: .playlist(Self.mix)).intent == .insertIntoDestinationIndexPath)
        // All Playlists takes nothing but opens while a drag hovers.
        let allPlaylists = host.collectionDropProposal(album, onto: .library, springLoads: true)
        #expect(allPlaylists.operation == .cancel)
        #expect(allPlaylists.intent == .insertIntoDestinationIndexPath)
        #expect(host.collectionDropProposal(album, onto: .library).intent == .unspecified)
    }

    @Test
    func `the page's gap: above the songs is the first, below them the last`() {
        #expect(MenuDragDrop.insertionIndex(row: nil, songCount: 3) == 0)
        #expect(MenuDragDrop.insertionIndex(row: 2, songCount: 3) == 2)
        #expect(MenuDragDrop.insertionIndex(row: 7, songCount: 3) == 3)
    }

    @Test
    func `a row the table moves goes to the gap it lands in`() {
        let list = ["A", "B", "C", "D"]
        func moved(from source: Int, to destination: Int) -> [String] {
            let gap = MenuDragDrop.insertionIndex(movingRowFrom: source, to: destination)
            return PlaylistStore.order(list, moving: [list[source]], toInsertionIndex: gap)
        }

        #expect(moved(from: 0, to: 2) == ["B", "C", "A", "D"])
        #expect(moved(from: 3, to: 1) == ["A", "D", "B", "C"])
        #expect(moved(from: 1, to: 3) == ["A", "C", "D", "B"])
        #expect(moved(from: 2, to: 0) == ["C", "A", "B", "D"])
        #expect(moved(from: 2, to: 2) == list)
    }

    @Test
    func `a row moved by the page's table goes through the host`() async throws {
        let environment = sandbox.makeEnvironment()
        let store = environment.playlistStore
        let playlist = store.createPlaylist(name: "Mix", songs: ["A", "B", "C", "D"].map { trackID in
            PlaylistEntry(trackID: "drag-\(trackID)", title: trackID, artistName: "Adele")
        })
        let entryIDs = try #require(store.playlist(for: playlist.id)).songs.map(\.entryID)
        let controller = PlaylistDetailViewController(playlistID: playlist.id, environment: environment)
        try await withWindow(showing: UINavigationController(rootViewController: controller)) { _ in
            await waitUntil("the songs show") {
                let items = controller.dataSource?.snapshot().itemIdentifiers ?? []
                return items.count(where: \.isSong) == 4
            }
            let section = try #require(controller.dataSource.snapshot().indexOfSection(.tracks))
            let source = IndexPath(row: 0, section: section)
            let destination = IndexPath(row: 2, section: section)

            // A drag of one row, or Reorder mode: the table moves it.
            let performer = RecordingDropPerformer()
            controller.menus.dropPerformerOverride = performer
            controller.dataSource.tableView(controller.tableView, moveRowAt: source, to: destination)
            #expect(performer.calls == ["move \(entryIDs[0]) in \(playlist.id) to 3"])

            controller.menus.dropPerformerOverride = nil
            controller.dataSource.tableView(controller.tableView, moveRowAt: source, to: destination)
            let titles = store.playlist(for: playlist.id)?.songs.map(\.title)
            #expect(titles == ["B", "C", "A", "D"])
        }
    }

    // MARK: - Drop results

    @Test
    func `an album, an artist and a playlist add their songs to the playlist`() async {
        let (host, performer, source) = makeHost()

        for subject in [MenuSubject.album(MenuFixtures.album25), .artist(MenuFixtures.adele), .playlist(Self.roadTrip)] {
            await host.performDrop([.subject(subject)], onto: .playlist(Self.mix))
        }

        #expect(performer.calls == Array(repeating: "add t1,t2 to \(Self.mix) at end", count: 3))
        #expect(source.asyncLoads == Array(repeating: [.songs], count: 3))
    }

    @Test
    func `songs keep their drag order, and a playlist dropped on itself adds nothing`() async {
        let (host, performer, _) = makeHost(listSongs: [MenuFixtures.skyfall])
        let selection = MenuSubject.selection(.songs([MenuFixtures.hello]))

        await host.performDrop(
            [.subject(.playlist(Self.mix)), .subject(selection), .subject(.album(MenuFixtures.album25))],
            onto: .playlistPage(Self.mix, index: 3),
        )

        #expect(performer.calls == ["add t1,t2 to \(Self.mix) at 3"])
    }

    @Test
    func `files are imported first, then added with the rest`() async {
        let (host, performer, _) = makeHost()
        let file = URL(fileURLWithPath: "/tmp/a.mp3")
        performer.imported = [SongRef(trackID: "t9", title: "Imported", artistName: "Adele")]

        await host.performDrop([.subject(.song(MenuFixtures.hello)), .audio(file)], onto: .playlistPage(Self.mix, index: 1))

        #expect(performer.calls == ["import a.mp3 then add", "add t1,t9 to \(Self.mix) at 1"])
    }

    @Test
    func `the page's own rows move to the gap`() async {
        let (host, performer, _) = makeHost()
        var first = MenuFixtures.hello
        first.entryID = "e1"
        var second = MenuFixtures.skyfall
        second.entryID = "e2"

        await host.performDrop([.subject(.song(first)), .subject(.song(second))], onto: .playlistPage(Self.mix, index: 4), isReorder: true)

        #expect(performer.calls == ["move e1,e2 in \(Self.mix) to 4"])
    }

    @Test
    func `the library imports files and refuses what was dragged in the app`() async {
        let (host, performer, _) = makeHost(at: .albums)
        let audio = URL(fileURLWithPath: "/tmp/b.flac")
        let list = URL(fileURLWithPath: "/tmp/Mix.musiclist")
        let other = URL(fileURLWithPath: "/tmp/Road Trip.musiclist")

        await host.performDrop(
            [.subject(.song(MenuFixtures.hello)), .audio(audio), .playlistFile(list), .playlistFile(other)],
            onto: .library,
        )
        await host.performDrop([.subject(.album(MenuFixtures.album25))], onto: .refusing)

        // The audio import waits for the playlist imports to be done with.
        #expect(performer.calls == ["import playlists Mix.musiclist,Road Trip.musiclist"])
        performer.finishPlaylistImports()
        #expect(performer.calls == ["import playlists Mix.musiclist,Road Trip.musiclist", "import b.flac"])
    }

    @Test
    func `dropped playlist files import one after another`() async throws {
        let environment = sandbox.makeEnvironment()
        let controller = UIViewController()
        let coordinator = PlaylistTransferCoordinator(viewController: controller, environment: environment)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DropImport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try ["One", "Two"].map { name in
            let url = folder.appendingPathComponent("\(name).musiclist")
            try Data("not a playlist".utf8).write(to: url)
            return url
        }
        let finished = DropTestFlag()

        try await withWindow(showing: controller) { _ in
            coordinator.handleImportedFiles(files) { finished.value = true }

            await waitUntil("the first file's alert shows") { controller.presentedViewController is UIAlertController }
            let first = try #require(controller.presentedViewController as? UIAlertController)
            await waitUntil("the first alert is up") { !first.isBeingPresented }
            try await Task.sleep(for: .milliseconds(300))
            // The second file waits for the first's alert.
            #expect(controller.presentedViewController === first)
            #expect(first.presentedViewController == nil)
            #expect(!finished.value)

            await tap(String(localized: "OK"), in: first)
            await waitUntil("the second file's alert shows") {
                (controller.presentedViewController as? UIAlertController).map { $0 !== first } ?? false
            }
            let second = try #require(controller.presentedViewController as? UIAlertController)
            #expect(second.title == String(localized: "Import Failed"))
            #expect(!finished.value)

            await tap(String(localized: "OK"), in: second)
            await waitUntil("both imports are done with") { finished.value }
        }
    }

    @Test
    func `a drop that comes to no songs still says so`() async {
        let (host, performer, _) = makeHost(listSongs: [])

        await host.performDrop([.subject(.artist(MenuFixtures.adele))], onto: .playlist(Self.mix))

        // `addDroppedSongs` with none fails as Add to Playlist does.
        #expect(performer.calls == ["add  to \(Self.mix) at end"])
    }

    @Test
    func `dropped lists are read together, all within one wait`() async {
        let environment = sandbox.makeEnvironment()
        let source = SlowListSource(delay: .milliseconds(600), songs: [MenuFixtures.hello, MenuFixtures.skyfall])
        let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(.playlists), factsSource: source)
        let performer = RecordingDropPerformer()
        host.dropPerformerOverride = performer
        let lists: [MenuDropPayload] = [
            .subject(.album(MenuFixtures.album25)), .subject(.album(MenuFixtures.serverAlbum)), .subject(.artist(MenuFixtures.adele)),
        ]

        // Each answers in 0.6 s: one after another would pass the 1.5 s.
        host.factsTimeout = .milliseconds(1500)
        await host.performDrop(lists, onto: .playlist(Self.mix))
        #expect(performer.calls == ["add t1,t2,t1,t2,t1,t2 to \(Self.mix) at end"])

        // None answers in time: the drop ends after about one wait.
        source.delay = .seconds(30)
        host.factsTimeout = .seconds(1)
        let clock = ContinuousClock()
        let start = clock.now
        await host.performDrop(lists, onto: .playlist(Self.mix))
        let elapsed = clock.now - start
        #expect(elapsed < .milliseconds(2500), "took \(elapsed)")
        #expect(performer.calls.last == "add  to \(Self.mix) at end")
    }

    @Test
    func `a drop on Liked Songs likes each song, once, wherever it lands`() throws {
        let environment = sandbox.makeEnvironment()
        let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(.playlists))
        let store = environment.playlistStore
        let likedID = Playlist.likedSongsPlaylistID

        host.addDroppedSongs([MenuFixtures.hello, MenuFixtures.skyfall], to: likedID, at: 0)
        host.addDroppedSongs([MenuFixtures.hello], to: likedID, at: nil)

        let liked = try #require(store.playlist(for: likedID)).songs.map(\.trackID)
        #expect(liked.sorted() == ["t1", "t2"])
        #expect(store.isLiked(trackID: "t1") && store.isLiked(trackID: "t2"))
    }

    @Test
    func `a drop between the page's songs inserts there, duplicates included`() {
        let environment = sandbox.makeEnvironment()
        let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(.playlists))
        let store = environment.playlistStore
        let mix = store.createPlaylist(name: "Mix", songs: [MenuFixtures.hello.playlistEntry, MenuFixtures.skyfall.playlistEntry])

        host.addDroppedSongs([MenuFixtures.hello], to: mix.id, at: 1)
        host.addDroppedSongs([MenuFixtures.skyfall], to: mix.id, at: nil)

        #expect(store.playlist(for: mix.id)?.songs.map(\.trackID) == ["t1", "t1", "t2", "t2"])
    }

    // MARK: - Spring loading

    @Test
    func `sidebar playlists and All Playlists open while a drag hovers; the Playlists tab too`() {
        let environment = sandbox.makeEnvironment()
        let sidebar = SidebarViewController(environment: environment)
        sidebar.loadViewIfNeeded()

        #expect(sidebar.collectionView.isSpringLoaded)
        #expect(sidebar.collectionView.dropDelegate != nil)
        #expect(SidebarViewController.springLoads(.playlist(Self.mix)))
        #expect(SidebarViewController.springLoads(.destination(.playlistList)))
        #expect(!SidebarViewController.springLoads(.destination(.albums)))
        #expect(!SidebarViewController.springLoads(.destination(.settings)))
        #expect(SidebarViewController.dropTarget(for: .playlist(Self.mix)) == .playlist(Self.mix))
        #expect(SidebarViewController.dropTarget(for: .destination(.songs)) == .library)
        #expect(RootDestination.playlistList.springLoadsTab)
        #expect(!RootDestination.albums.springLoadsTab)
    }

    // MARK: - Helpers

    private static func text(of provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                continuation.resume(returning: (object as? NSString).map(String.init))
            }
        }
    }

    private static func fileData(of provider: NSItemProvider, type: String) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                continuation.resume(returning: url.flatMap { try? Data(contentsOf: $0) })
            }
        }
    }

    private static func fileProvider(type: String, name: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) { completion in
            completion(nil, false, CocoaError(.fileNoSuchFile))
            return nil
        }
        return provider
    }
}

/// Records what a drop does, in order.
@MainActor
final class RecordingDropPerformer: MenuDropPerforming {
    private(set) var calls: [String] = []
    /// The songs an import hands on.
    var imported: [SongRef] = []

    func addDroppedSongs(_ songs: [SongRef], to playlistID: UUID, at index: Int?) {
        calls.append("add \(songs.map(\.trackID).joined(separator: ",")) to \(playlistID) at \(index.map(String.init) ?? "end")")
    }

    func moveDroppedRows(_ entryIDs: [String], in playlistID: UUID, to index: Int) {
        calls.append("move \(entryIDs.joined(separator: ",")) in \(playlistID) to \(index)")
    }

    func importDroppedAudio(_ urls: [URL], then: (@MainActor ([SongRef]) -> Void)?, cleanup: @escaping @Sendable () -> Void) {
        let names = urls.map(\.lastPathComponent).joined(separator: ",")
        calls.append(then == nil ? "import \(names)" : "import \(names) then add")
        then?(imported)
        cleanup()
    }

    /// The playlist imports' `then`, run by `finishPlaylistImports`.
    private var playlistImportsDone: [@MainActor () -> Void] = []

    func importDroppedPlaylists(_ urls: [URL], then: @escaping @MainActor () -> Void) {
        calls.append("import playlists \(urls.map(\.lastPathComponent).joined(separator: ","))")
        playlistImportsDone.append(then)
    }

    /// The playlist imports' alerts are gone.
    func finishPlaylistImports() {
        let done = playlistImportsDone
        playlistImportsDone = []
        done.forEach { $0() }
    }

    func songs(inPlaylistFiles urls: [URL]) async -> [SongRef] {
        calls.append("read \(urls.map(\.lastPathComponent).joined(separator: ","))")
        return []
    }
}

/// Answers each list after `delay`.
@MainActor
final class SlowListSource: MenuFactsSource {
    var delay: Duration
    let songs: [SongRef]

    init(delay: Duration, songs: [SongRef]) {
        self.delay = delay
        self.songs = songs
    }

    func quickFacts(for _: MenuRequest) -> MenuFacts {
        MenuFixtures.facts()
    }

    func facts(_: Set<FactKind>, for _: MenuRequest) async -> MenuFacts {
        MenuFacts(loaded: [])
    }

    func queueHolds(_: String, at _: Int) -> Bool {
        true
    }

    func listSongs(for _: MenuRequest) async -> [SongRef] {
        try? await Task.sleep(for: delay)
        return songs
    }
}

@MainActor
final class DropTestFlag {
    var value = false
}

private extension PlaylistDetailItem {
    var isSong: Bool {
        guard case .song = self else { return false }
        return true
    }
}
