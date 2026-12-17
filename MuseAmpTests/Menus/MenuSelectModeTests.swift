//
//  MenuSelectModeTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

/// Select mode by two-finger pan, and the album page's Select mode, whose
/// Delete removes only the selected songs that are downloaded.
@Suite(.serialized)
@MainActor
struct MenuSelectModeTests {
    // MARK: Two-finger pan

    @Test
    func `a two-finger pan starts Select mode only on a list that has one`() {
        let environment = TestLibrarySandbox().makeEnvironment()
        let withSelectMode: [MenuPlace.Screen] = [
            .albums, .artists, .songs(artistKey: nil), .songs(artistKey: "adele"), .playlists, .album(id: "1001"),
        ]
        let withoutSelectMode: [MenuPlace.Screen] = [
            .artist(key: "adele"), .playlist(id: UUID()), .search, .downloads, .sidebar, .miniPlayer, .nowPlaying,
            .queue, .lyrics,
        ]
        let page = PageHandlerStub()
        for screen in withSelectMode + withoutSelectMode {
            let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(screen))
            // No screen to enter Select mode on: nothing starts.
            #expect(!host.beginsSelectionOnTwoFingerPan(overRow: true), "\(screen)")
            host.pageHandler = page
            #expect(host.beginsSelectionOnTwoFingerPan(overRow: true) == withSelectMode.contains(screen), "\(screen)")
            #expect(!host.beginsSelectionOnTwoFingerPan(overRow: false), "\(screen)")

            host.twoFingerPanDidBegin()
            host.place.isSelecting = true
            // Already selecting: the pan only selects more rows.
            host.twoFingerPanDidBegin()
        }
        #expect(page.commands.count == withSelectMode.count + withoutSelectMode.count)
        #expect(page.commands.allSatisfy { $0 == .select })

        // The pages without a Select mode never take part in the
        // interaction; the lists with one answer through the host.
        let selector = #selector(UITableViewDelegate.tableView(_:shouldBeginMultipleSelectionInteractionAt:))
        let without: [AnyClass] = [
            PlaylistDetailViewController.self, ArtistDetailViewController.self, DownloadsViewController.self,
            SearchViewController.self,
        ]
        for type in without {
            #expect(!type.instancesRespond(to: selector), "\(type)")
        }
        let with: [AnyClass] = [
            SongLibraryViewController.self, ArtistsViewController.self, SongsViewController.self,
            PlaylistViewController.self, AlbumDetailViewController.self,
        ]
        for type in with {
            #expect(type.instancesRespond(to: selector), "\(type)")
        }
    }

    @Test
    func `a two-finger pan on the Albums tab enters Select mode`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        try await sandbox.ingestTrack(
            makeMockTrack(trackID: "pan-1", relativePath: "Artist/Album/pan-1.m4a", title: "pan-1"),
            into: environment.libraryDatabase,
        )
        let controller = SongLibraryViewController(environment: environment)
        try await withWindow(showing: UINavigationController(rootViewController: controller)) { window in
            controller.reloadAlbums(animatingDifferences: false)
            await waitUntil("the album is listed") { controller.tableView.numberOfSections > 0 }
            window.layoutIfNeeded()
            let row = IndexPath(row: 0, section: 0)

            #expect(controller.tableView(controller.tableView, shouldBeginMultipleSelectionInteractionAt: row))
            controller.tableView(controller.tableView, didBeginMultipleSelectionInteractionAt: row)

            #expect(controller.isEditing)
            #expect(controller.menus.place.isSelecting)
            #expect(controller.navigationItem.leftBarButtonItem?.accessibilityIdentifier == "albums.done")
            #expect(controller.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "albums.selectionActions")
        }
        withExtendedLifetime(sandbox) {}
    }

    // MARK: The album page

    @Test
    func `the album page offers Select, and a two-finger pan selects songs that Delete removes`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let songIDs = ["album-sel-1", "album-sel-2", "album-sel-3"]
        for songID in songIDs {
            try await sandbox.ingestTrack(
                makeMockTrack(trackID: songID, relativePath: "Artist/Album/\(songID).m4a", title: songID, fileSizeBytes: 4096),
                into: environment.libraryDatabase,
            )
        }
        let page = AlbumDetailViewController(
            reference: AlbumReference(albumID: "album-1", title: "Album", artistName: "Artist"),
            environment: environment,
        )
        let navigation = UINavigationController(rootViewController: UIViewController())
        try await withWindow(showing: navigation) { window in
            navigation.pushViewController(page, animated: false)
            window.layoutIfNeeded()
            await waitUntil("the page shows the songs") { page.rows.count == songIDs.count }

            // The page's "…" offers Select.
            let more = page.menus.plan(page.albumMenuSubject, surface: .pageButton, knownSongs: page.knownAlbumSongs)
            #expect(MenuFixtures.item(.select, in: more) != nil, "\(more.outline)")

            // The pan starts over a song, never over the header.
            let header = try #require(page.dataSource.indexPath(for: .header))
            #expect(!page.tableView(page.tableView, shouldBeginMultipleSelectionInteractionAt: header))
            let songRows = page.rows.compactMap { page.dataSource.indexPath(for: .track(id: $0.id)) }
            try #require(songRows.count == songIDs.count)
            #expect(page.tableView(page.tableView, shouldBeginMultipleSelectionInteractionAt: songRows[0]))
            page.tableView(page.tableView, didBeginMultipleSelectionInteractionAt: songRows[0])
            #expect(page.isEditing)
            #expect(page.menus.place.isSelecting)
            #expect(page.navigationItem.leftBarButtonItem?.accessibilityIdentifier == "album.done")
            #expect(page.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "album.selectionActions")

            // The pan selects the rows it passes; the selection's songs
            // carry their files.
            for indexPath in songRows.prefix(2) {
                page.tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
                page.tableView(page.tableView, didSelectRowAt: indexPath)
            }
            let selection = try #require(page.currentSelection())
            #expect(selection.count == 2)
            // A drag of a chosen row carries both chosen rows.
            let dragged = try #require(page.songRef(at: songRows[1]))
            #expect(page.menus.dragItems(for: .song(dragged), selection: page.selectedSongSubjects()).count == 2)
            #expect(page.menus.dragItems(for: .song(dragged)).count == 1)
            let plan = page.menus.plan(.selection(selection), surface: .pageButton)
            #expect(plan.outline.hasPrefix("«2 Songs» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >] [Export]"), "\(plan.outline)")
            #expect(plan.outline.hasSuffix("[Delete from Library!⚠]"), "\(plan.outline)")

            #expect(page.menus.performFirstOffered([.deleteFromLibrary], on: .selection(selection)))
            let alert = try await presentedAlert(on: navigation)
            #expect(alert.title == String(localized: "Delete 2 Downloaded Songs?"))
            await tap(String(localized: "Delete from Library"), in: alert)

            await waitUntil("the two songs are deleted") {
                (try? environment.libraryDatabase.allTracks().count) == 1
            }
            await waitUntil("Select mode ends") { !page.isEditing }
            await waitUntil("the page shows the last song") { page.rows.count == 1 }
            #expect(page.navigationItem.leftBarButtonItem == nil)

            // Deleting the last song closes the page.
            page.performPageCommand(.selectAll)
            let last = try #require(page.currentSelection())
            #expect(last.count == 1)
            #expect(page.menus.performFirstOffered([.deleteFromLibrary], on: .selection(last)))
            let lastAlert = try await presentedAlert(on: navigation)
            #expect(lastAlert.title == String(localized: "Delete 1 Downloaded Song?"))
            await tap(String(localized: "Delete from Library"), in: lastAlert)
            await waitUntil("the empty page closes") { navigation.viewControllers.count == 1 }
        }
        withExtendedLifetime(sandbox) {}
    }

    /// Every song row of the album page can be edited (Select mode), so a
    /// row with nothing to swipe gets an empty swipe, never the system's
    /// Delete, and in Select mode no row swipes (review-p4 M3). A row whose
    /// file is gone has no Delete, as a song only on the server has none.
    @Test
    func `an album page row without Delete swipes to nothing`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        for songID in ["swipe-1", "swipe-2"] {
            try await sandbox.ingestTrack(
                makeMockTrack(trackID: songID, relativePath: "Artist/Album/\(songID).m4a", title: songID),
                into: environment.libraryDatabase,
            )
        }
        let gone = try #require(environment.libraryDatabase.trackOrNil(byID: "swipe-2"))
        try FileManager.default.removeItem(at: environment.paths.absoluteAudioURL(for: gone.relativePath))
        let page = AlbumDetailViewController(
            reference: AlbumReference(albumID: "album-1", title: "Album", artistName: "Artist"),
            environment: environment,
        )
        let navigation = UINavigationController(rootViewController: UIViewController())
        try await withWindow(showing: navigation) { window in
            navigation.pushViewController(page, animated: false)
            window.layoutIfNeeded()
            await waitUntil("the page shows the songs") { page.rows.count == 2 }
            var rowOf: [String: IndexPath] = [:]
            for row in page.rows {
                let indexPath = try #require(page.dataSource.indexPath(for: .track(id: row.id)))
                rowOf[row.songID] = indexPath
            }
            let downloaded = try #require(rowOf["swipe-1"])
            let missing = try #require(rowOf["swipe-2"])
            #expect(page.dataSource.tableView(page.tableView, canEditRowAt: missing))

            let delete = page.tableView(page.tableView, trailingSwipeActionsConfigurationForRowAt: downloaded)
            #expect(delete?.actions.compactMap(\.title) == [String(localized: "Delete")])
            let none = try #require(page.tableView(page.tableView, trailingSwipeActionsConfigurationForRowAt: missing))
            #expect(none.actions.isEmpty)

            page.performPageCommand(.select)
            for indexPath in [downloaded, missing] {
                let swipe = try #require(page.tableView(page.tableView, trailingSwipeActionsConfigurationForRowAt: indexPath))
                #expect(swipe.actions.isEmpty)
            }
        }
        withExtendedLifetime(sandbox) {}
    }

    @Test
    func `an album page selection of songs none of which is downloaded offers no Delete or Export`() {
        let selection = MenuSubject.selection(.songs([MenuFixtures.hello, MenuFixtures.skyfall]))
        let plan = MenuFixtures.plan(selection, at: .album(id: "900"), surface: .pageButton)
        #expect(plan.outline == "«2 Songs» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >] [Copy >]", "\(plan.outline)")
        #expect(MenuFixtures.item(.deleteFromLibrary, in: plan) == nil)
    }

    // MARK: Deleting part of a selection

    /// 12 of an album's 30 songs are selected, 7 of them downloaded: Delete
    /// removes those 7 in one write with one library notification, and its
    /// alert tells the space their files take, measured from the files.
    @Test
    func `Delete on 12 of 30 selected songs removes only the downloaded ones`() async throws {
        try await withMixedAlbum { host, controller, environment, selected, downloaded in
            let notifications = LibraryChangeCounter(trackIDs: Set(downloaded.map(\.trackID)))
            let expectedBytes = try downloaded.reduce(Int64.zero) { total, song in
                let path = try #require(song.relativePath)
                let size = try #require(environment.paths.absoluteAudioURL(for: path).resourceValues(forKeys: [.fileSizeKey]).fileSize)
                return total + Int64(size)
            }

            // A loaded test machine may take longer than the alert waits.
            host.freedBytesTimeout = .seconds(30)
            #expect(host.performFirstOffered([.deleteFromLibrary], on: .selection(.songs(selected))))
            let alert = try await presentedAlert(on: controller)
            #expect(alert.title == String(localized: "Delete 7 Downloaded Songs?"))
            let size = ByteCountFormatter.string(fromByteCount: expectedBytes, countStyle: .file)
            #expect(alert.message == String(localized: "The \(5) selected songs that are not downloaded stay. This cannot be undone.")
                + "\n" + String(localized: "This frees \(size)."))
            #expect(alert.preferredAction?.style == .destructive)

            await tap(String(localized: "Delete from Library"), in: alert)
            await waitUntil("the downloaded songs are deleted") {
                (try? environment.libraryDatabase.allTracks().count) == 18 - 7
            }
            let remaining = try Set(environment.libraryDatabase.allTracks().map(\.trackID))
            #expect(remaining.isDisjoint(with: downloaded.map(\.trackID)))
            #expect(remaining.count == 11)
            // One write, one notification.
            await waitUntil("the library change is posted") { notifications.count > 0 }
            try await Task.sleep(for: .milliseconds(300))
            #expect(notifications.count == 1)
        }
    }

    @Test
    func `Cancel on the alert deletes nothing`() async throws {
        try await withMixedAlbum { host, controller, environment, selected, downloaded in
            let notifications = LibraryChangeCounter(trackIDs: Set(downloaded.map(\.trackID)))
            #expect(host.performFirstOffered([.deleteFromLibrary], on: .selection(.songs(selected))))
            let alert = try await presentedAlert(on: controller)

            await tap(String(localized: "Cancel"), in: alert)
            try await Task.sleep(for: .milliseconds(300))
            #expect(try environment.libraryDatabase.allTracks().count == 18)
            for song in downloaded {
                let path = try #require(song.relativePath)
                #expect(FileManager.default.fileExists(atPath: environment.paths.absoluteAudioURL(for: path).path))
            }
            #expect(notifications.count == 0)
        }
    }

    // MARK: Server albums and the size line

    /// A server album shows Delete when any of its songs is on this device
    /// and deletes those only; with none downloaded it has no Delete.
    @Test
    func `a server album offers Delete for its downloaded songs only`() {
        let subject = MenuSubject.album(MenuFixtures.serverAlbum)
        let partly = MenuFixtures.listFacts(downloaded: ["t1"])
        let plan = MenuFixtures.plan(subject, at: .albums, facts: partly)
        #expect(MenuFixtures.item(.deleteFromLibrary, in: plan) != nil, "\(plan.outline)")
        #expect(MenuAction.songsToDelete(partly, subject) == [MenuFixtures.hello])
        let alert = MenuAction.deleteConfirmation(partly, subject)
        #expect(alert.title == String(localized: "Delete 1 Downloaded Song?"))
        #expect(alert.message == String(localized: "This cannot be undone."))

        let none = MenuFixtures.plan(subject, at: .albums, facts: MenuFixtures.listFacts(downloaded: []))
        #expect(MenuFixtures.item(.deleteFromLibrary, in: none) == nil, "\(none.outline)")

        // A library album still deletes every row, a missing file too (M5):
        // its rows carry their files.
        let library = MenuSubject.album(MenuFixtures.album25)
        let noFiles = MenuFixtures.listFacts(songs: [MenuFixtures.hello, MenuFixtures.skyfall].map(MenuFixtures.libraryRow), downloaded: [])
        #expect(MenuAction.songsToDelete(noFiles, library) == noFiles.songs(of: library))
        #expect(MenuAction.songsToDelete(noFiles, library).count == 2)
        #expect(MenuAction.deleteConfirmation(noFiles, library).message == "Delete \"25\" and its 2 songs? This cannot be undone.")
    }

    /// An album page with one song downloaded is a library album, so its
    /// Export shows; its Delete still takes only the downloaded songs, 3 of
    /// 10, and says so (review-p4 H1).
    @Test
    func `a partly downloaded album page deletes its downloaded songs only`() async {
        let songs = Self.partlyDownloadedSongs()
        let downloaded = Array(songs.prefix(3))
        let subject = MenuSubject.album(Self.partlyDownloadedAlbum)
        let facts = MenuFixtures.listFacts(songs: songs, downloaded: Set(downloaded.map(\.trackID)))
        let plan = MenuFixtures.plan(subject, at: .album(id: "1001"), surface: .pageButton, facts: facts)
        #expect(MenuFixtures.item(.export, in: plan) != nil, "\(plan.outline)")
        #expect(MenuFixtures.item(.deleteFromLibrary, in: plan) != nil, "\(plan.outline)")

        #expect(MenuAction.songsToDelete(facts, subject) == downloaded)
        let alert = MenuAction.deleteConfirmation(facts, subject)
        #expect(alert.title == String(localized: "Delete 3 Downloaded Songs?"))
        #expect(alert.message == String(localized: "This cannot be undone."))
        #expect(alert.confirmTitle == String(localized: "Delete from Library"))

        let performer = RecordingMenuPerformer()
        await MenuCatalogue.action(.deleteFromLibrary).perform(MenuInvocation(
            action: .deleteFromLibrary,
            subject: subject,
            place: MenuPlace(.album(id: "1001")),
            argument: .none,
            facts: facts,
            performer: performer,
        ))
        #expect(performer.calls == ["deleteFromLibrary \(downloaded.map(\.trackID).joined(separator: ","))"])

        // Every row downloaded: the album leaves the library, as the alert says.
        let whole = MenuFixtures.listFacts(songs: downloaded, downloaded: Set(downloaded.map(\.trackID)))
        #expect(MenuAction.deleteConfirmation(whole, subject).message == "Delete \"Mixed\" and its 3 songs? This cannot be undone.")
    }

    /// Confirmed, that Delete takes the 3 downloaded songs out of the
    /// library and Up Next; the 7 streamed songs stay queued, the one
    /// playing too.
    @Test
    func `deleting a partly downloaded album page keeps its streamed songs in the queue`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        var songs = Self.partlyDownloadedSongs()
        for index in 0 ..< 3 {
            let path = try #require(songs[index].relativePath)
            let record = try await sandbox.ingestTrack(
                makeMockTrack(trackID: songs[index].trackID, relativePath: path, title: songs[index].title),
                into: environment.libraryDatabase,
            )
            songs[index].relativePath = record.relativePath
        }
        let albumSongs = songs

        // The sixth song (streamed) playing; after it the other streamed
        // songs, then the downloaded ones. (Started mid-list, the queue
        // here held only the songs from the start on.)
        let harness = try PlaybackHarness()
        harness.controller.setUIPublishingSuspended(false)
        let paths = LibraryPaths(baseDirectory: harness.sandbox.baseDirectory)
        let queued = Array(albumSongs[5...]) + albumSongs[..<3]
        let tracks = try queued.map { song in
            let url = paths.absoluteAudioURL(for: "Queue/Album/\(song.trackID).wav")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([0]).write(to: url)
            return PlaybackTrack(
                id: song.trackID,
                title: song.title,
                artistName: song.artistName,
                albumName: "Mixed",
                durationInSeconds: PlaybackHarness.trackDuration,
                localFileURL: url,
            )
        }
        try #require(await harness.controller.play(tracks: tracks, startAt: 0, source: .library))
        let downloaded = Set(albumSongs.prefix(3).map(\.trackID))
        let queuedBefore = harness.controller.latestSnapshot.queue.map(\.id)
        try #require(queuedBefore == queued.map(\.trackID))

        let controller = UIViewController()
        let host = MenuHost(
            environment: environment,
            viewController: controller,
            place: MenuPlace(.album(id: "1001")),
            playbackController: harness.controller,
        )
        host.freedBytesTimeout = .seconds(30)
        try await withWindow(showing: controller) { _ in
            #expect(host.performFirstOffered([.deleteFromLibrary], on: .album(Self.partlyDownloadedAlbum), knownSongs: { albumSongs }))
            let alert = try await presentedAlert(on: controller)
            #expect(alert.title == String(localized: "Delete 3 Downloaded Songs?"))
            await tap(String(localized: "Delete from Library"), in: alert)
            await waitUntil("the delete started") { host.lastDeletion != nil }
            await host.lastDeletion?.value
        }

        #expect(try environment.libraryDatabase.allTracks().isEmpty)
        // The downloaded songs leave the queue; the playing streamed song
        // and the streamed songs after it stay, in order.
        let snapshot = harness.controller.latestSnapshot
        Attachment.record("review-p4 H1 queue before=\(queuedBefore) after=\(snapshot.queue.map(\.id))", named: "review-p4-H1.txt")
        #expect(downloaded.isDisjoint(with: snapshot.queue.map(\.id)))
        #expect(snapshot.currentTrack?.id == albumSongs[5].trackID)
        #expect(snapshot.queue.map(\.id) == albumSongs[5...].map(\.trackID))
        #expect(snapshot.upcoming.map(\.id) == albumSongs.suffix(4).map(\.trackID))
        withExtendedLifetime(sandbox) {}
    }

    /// One builder makes every Delete from Library alert; one that removes
    /// more than one song adds the space freed once it is measured.
    @Test
    func `every Delete from Library alert of more than one song tells the space it frees`() {
        var facts = MenuFixtures.listFacts()
        let size = ByteCountFormatter.string(fromByteCount: 312_000_000, countStyle: .file)
        let line = "\n" + String(localized: "This frees \(size).")
        let subjects: [MenuSubject] = [
            .album(MenuFixtures.album25),
            .album(MenuFixtures.serverAlbum),
            .selection(.albums([MenuFixtures.album25])),
            .selection(.songs([MenuFixtures.hello, MenuFixtures.skyfall].map(MenuFixtures.libraryRow))),
        ]
        for subject in subjects {
            #expect(MenuCatalogue.action(.deleteFromLibrary).confirmation?(facts, subject).message.hasSuffix(line) == false)
        }
        facts.freedBytes = 312_000_000
        facts.loaded.insert(.freedBytes)
        for subject in subjects {
            let alert = MenuCatalogue.action(.deleteFromLibrary).confirmation?(facts, subject)
            #expect(alert?.message.hasSuffix(line) == true, "\(subject): \(alert?.message ?? "")")
            #expect(alert?.confirmTitle == String(localized: "Delete from Library"))
        }
        #expect(MenuAction.deleteConfirmation(facts, .album(MenuFixtures.album25)).message
            == String(localized: "Delete \"25\" and its 2 songs? This cannot be undone.") + line)
        // One song: no size.
        let one = MenuAction.deleteConfirmation(facts, .song(MenuFixtures.hello))
        #expect(one.message == "Delete \"Hello\" from your library? This cannot be undone.")
    }

    @Test
    func `the alert waits briefly for the size, and shows without it when the files are slow`() async throws {
        let controller = UIViewController()
        let source = FakeMenuFactsSource(quick: MenuFixtures.listFacts())
        let host = MenuHost(
            environment: TestLibrarySandbox().makeEnvironment(),
            viewController: controller,
            place: MenuPlace(.albums),
            factsSource: source,
            performer: RecordingMenuPerformer(),
        )
        let subject = MenuSubject.album(MenuFixtures.album25)
        try await withWindow(showing: controller) { _ in
            source.fileBytes = 2048
            #expect(host.performFirstOffered([.deleteFromLibrary], on: subject))
            let measured = try await presentedAlert(on: controller)
            let size = ByteCountFormatter.string(fromByteCount: 2048, countStyle: .file)
            #expect(measured.message?.hasSuffix(String(localized: "This frees \(size).")) == true, "\(measured.message ?? "")")
            await tap(String(localized: "Cancel"), in: measured)
            await waitUntil("the alert is gone") { controller.presentedViewController == nil }

            source.fileBytesDelay = .seconds(20)
            host.freedBytesTimeout = .milliseconds(100)
            let start = ContinuousClock.now
            #expect(host.performFirstOffered([.deleteFromLibrary], on: subject))
            let unmeasured = try await presentedAlert(on: controller)
            #expect(ContinuousClock.now - start < .seconds(10))
            #expect(unmeasured.message == String(localized: "Delete \"25\" and its 2 songs? This cannot be undone."))
            await tap(String(localized: "Cancel"), in: unmeasured)
        }
    }

    // MARK: A large delete

    /// Select All › Delete on 2,000 songs: the files and rows go off the
    /// main thread (review-p4 M2). The call returns before anything is
    /// deleted. The test attaches its measures: the call, the main thread's
    /// longest pause during the delete, and the old way, on the main
    /// thread, on 2,000 more.
    @Test
    func `deleting 2,000 songs does not hold the main thread`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        // Two albums of 2,000 files, indexed in one scan.
        for album in ["big-new", "big-old"] {
            let folder = database.paths.absoluteAudioURL(for: "\(album)/x.m4a").deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for number in 0 ..< 2000 {
                try Data(repeating: 0xAB, count: 512).write(to: folder.appendingPathComponent("\(album)-\(number).m4a"))
            }
        }
        try await database.syncLibrary()
        let environment = AppEnvironment(databaseManager: database.databaseManager)
        let all = try environment.libraryDatabase.allTracks()
        let songs = all.filter { $0.albumID == "big-new" }.map(SongRef.init)
        let old = all.filter { $0.albumID == "big-old" }.map(\.trackID)
        try #require(songs.count == 2000)
        try #require(old.count == 2000)

        let host = MenuHost(environment: environment, viewController: UIViewController(), place: MenuPlace(.songs(artistKey: nil)))
        let start = ContinuousClock.now
        host.deleteFromLibrary(songs)
        let call = ContinuousClock.now - start
        // Nothing went on the way: the call only started the work.
        #expect(try environment.libraryDatabase.allTracks().count == 4000)
        let deletion = try #require(host.lastDeletion)

        let heartbeat = MainThreadHeartbeat()
        heartbeat.start()
        let deleteStart = ContinuousClock.now
        await deletion.value
        let total = ContinuousClock.now - deleteStart
        // The library's notification of it reaches the screens meanwhile.
        try await Task.sleep(for: .milliseconds(300))
        heartbeat.stop()

        #expect(try Set(environment.libraryDatabase.allTracks().map(\.trackID)) == Set(old))
        let firstFile = try #require(songs.first?.relativePath)
        #expect(!FileManager.default.fileExists(atPath: environment.paths.absoluteAudioURL(for: firstFile).path))
        #expect(call < .milliseconds(500))

        // The old way, for the measure only.
        let oldStart = ContinuousClock.now
        environment.libraryDatabase.removeTracks(trackIDs: old)
        let oldWay = ContinuousClock.now - oldStart
        #expect(try environment.libraryDatabase.allTracks().isEmpty)
        Attachment.record("""
        review-p4 M2: 2,000 songs. deleteFromLibrary returned in \(call); the delete took \(total), \
        the main thread's longest pause meanwhile \(heartbeat.longestPause). The old way held the main thread \(oldWay).
        """, named: "review-p4-M2.txt")
        withExtendedLifetime(sandbox) {}
    }

    // MARK: Library lists

    /// Sort By while selecting reloads every row: the rows chosen stay
    /// chosen and VoiceOver hears of it (review-p4 M4). Select All reports
    /// its selection too (L1).
    @Test
    func `Select mode keeps its selection across a new sort, and Select All reports it`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        // Titles A to E, each longer than the last: by duration (longest
        // first) the order turns around.
        let names = ["Alpha", "Bravo", "Charlie", "Delta", "Echo"]
        for (index, name) in names.enumerated() {
            try await sandbox.ingestTrack(
                Self.track("keep-\(index)", title: name, seconds: Double(100 * (index + 1))),
                into: environment.libraryDatabase,
            )
        }
        // One artist's songs: its sort is not stored.
        let page = SongsViewController(environment: environment, artist: ArtistReference(name: "Artist"))
        page.sortOption = .title
        try await withWindow(showing: UINavigationController(rootViewController: page)) { window in
            await waitUntil("the songs are listed by title") { page.allSongs.map(\.title) == names }
            window.layoutIfNeeded()
            page.performPageCommand(.select)
            let chosen: Set = ["keep-1", "keep-2", "keep-4"]
            for trackID in chosen {
                let indexPath = try #require(page.dataSource.indexPath(for: .primary(trackID)))
                page.tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
            }
            let changes = page.menus.selectionChangeCount

            page.performPageCommand(.sort(LibrarySongSortOption.duration.rawValue))
            await waitUntil("the songs are listed by duration") { page.allSongs.map(\.title) == Array(names.reversed()) }

            #expect(page.isEditing)
            let selected = (page.tableView.indexPathsForSelectedRows ?? []).compactMap { page.dataSource.itemIdentifier(for: $0)?.identifier }
            #expect(Set(selected) == chosen)
            #expect(page.currentSelection()?.count == 3)
            #expect(page.menus.selectionChangeCount > changes)

            let beforeAll = page.menus.selectionChangeCount
            page.performPageCommand(.selectAll)
            #expect(page.tableView.indexPathsForSelectedRows?.count == names.count)
            #expect(page.menus.selectionChangeCount == beforeAll + 1)
        }
        withExtendedLifetime(sandbox) {}
    }

    // MARK: Support

    private static let partlyDownloadedAlbum = AlbumRef(id: "1001", title: "Mixed", artistName: "Artist", origin: .library)

    /// The album page's 10 songs: the first 3 downloaded (library rows,
    /// with their files, as the page forwards them), the other 7 only on
    /// the server.
    private static func partlyDownloadedSongs() -> [SongRef] {
        (1 ... 10).map { number in
            let trackID = "\(1_001_000 + number)"
            var song = SongRef(trackID: trackID, title: "Song \(number)", artistName: "Artist", albumID: "1001", albumTitle: "Mixed")
            if number <= 3 {
                song.relativePath = "Artist/Mixed/\(trackID).m4a"
            }
            return song
        }
    }

    /// A library song of the artist "Artist" that lasts `seconds`.
    private static func track(_ trackID: String, title: String, seconds: Double) -> AudioTrackRecord {
        AudioTrackRecord(
            trackID: trackID,
            albumID: "album-1",
            fileExtension: "m4a",
            relativePath: "Artist/Album/\(trackID).m4a",
            fileSizeBytes: 1024,
            fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
            durationSeconds: seconds,
            title: title,
            artistName: "Artist",
            albumTitle: "Album",
            albumArtistName: "Artist",
            trackNumber: nil,
            discNumber: 1,
            genreName: nil,
            composerName: nil,
            releaseDate: nil,
            hasEmbeddedLyrics: false,
            hasEmbeddedArtwork: false,
            sourceKind: .unknown,
            createdAt: Date(),
            updatedAt: Date(),
        )
    }

    /// An album page's 30 songs: 18 downloaded (library rows, as the page
    /// forwards them, with their files) and 12 only on the server. The
    /// selection takes 7 downloaded and 5 server songs.
    private func withMixedAlbum(
        _ body: @MainActor (MenuHost, UIViewController, AppEnvironment, [SongRef], [SongRef]) async throws -> Void,
    ) async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        var library: [SongRef] = []
        for number in 1 ... 18 {
            let record = try await sandbox.ingestTrack(
                makeMockTrack(
                    trackID: "mixed-\(number)",
                    relativePath: "Artist/Album/mixed-\(number).m4a",
                    title: "Mixed \(number)",
                    fileSizeBytes: Int64(1000 * number),
                ),
                into: environment.libraryDatabase,
            )
            library.append(SongRef(record))
        }
        // One file grew after it was indexed: the alert reads the files,
        // not the sizes the library stored.
        let grownPath = try #require(library[0].relativePath)
        let grown = environment.paths.absoluteAudioURL(for: grownPath)
        let handle = try FileHandle(forWritingTo: grown)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(count: 50000))
        try handle.close()

        let server = (19 ... 30).map { number in
            SongRef(trackID: "\(900_000 + number)", title: "Server \(number)", artistName: "Artist", albumID: "1001")
        }
        let downloaded = Array(library.prefix(7))
        let selected = downloaded + server.prefix(5)

        let controller = UIViewController()
        let host = MenuHost(environment: environment, viewController: controller, place: MenuPlace(.album(id: "1001"), isSelecting: true))
        try await withWindow(showing: controller) { _ in
            try await body(host, controller, environment, selected, downloaded)
        }
        withExtendedLifetime(sandbox) {}
    }

    private func presentedAlert(on controller: UIViewController) async throws -> UIAlertController {
        await waitUntil("the alert shows") { controller.presentedViewController is UIAlertController }
        return try #require(controller.presentedViewController as? UIAlertController)
    }
}

/// Ticks on the main thread every few milliseconds and keeps the longest
/// gap between two ticks: the longest time the main thread was held.
@MainActor
private final class MainThreadHeartbeat {
    private(set) var longestPause: Duration = .zero
    private var task: Task<Void, Never>?

    func start() {
        task = Task { @MainActor [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                let now = ContinuousClock.now
                guard let self else { return }
                longestPause = max(longestPause, now - last)
                last = now
            }
        }
    }

    func stop() {
        task?.cancel()
    }
}

/// A screen that only records what Select mode was asked to do.
@MainActor
private final class PageHandlerStub: MenuPageHandling {
    var commands: [MenuPageCommand] = []

    var menuPageFact: MenuPageFact {
        MenuPageFact(itemCount: 3)
    }

    func menuPageSongs() async -> [SongRef] {
        []
    }

    func performPageCommand(_ command: MenuPageCommand) {
        commands.append(command)
    }
}

/// Counts the library notifications that delete any of `trackIDs`, so
/// other tests' changes are not counted.
@MainActor
private final class LibraryChangeCounter {
    private(set) var count = 0
    private nonisolated(unsafe) var observer: NSObjectProtocol?

    init(trackIDs: Set<String>) {
        observer = NotificationCenter.default.addObserver(forName: .libraryDidSync, object: nil, queue: .main) { [weak self] notification in
            guard let change = notification.userInfo?[AppNotificationUserInfoKey.libraryChange] as? LibraryChange,
                  !change.deletedTrackIDs.isDisjoint(with: trackIDs)
            else { return }
            MainActor.assumeIsolated {
                self?.count += 1
            }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}
