import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

/// Every page's "…", Select mode's menu and the recent searches (plan §4.8,
/// §4.9, §5), as outlines in the notation of `MenuPlannerTests`.
@Suite(.serialized)
@MainActor
struct MenuPagePlannerTests {
    private nonisolated static let byAlbum = MenuSortOption(id: "album", title: "Album", symbol: "square.stack")
    private nonisolated static let byArtist = MenuSortOption(id: "artist", title: "Artist", symbol: "person")

    /// What a page's "…" knows when it opens: its rows, its orders, no
    /// songs read yet.
    private static func pageFacts(
        for page: MenuPage,
        itemCount: Int = 3,
        sortOptions: [MenuSortOption] = [byAlbum, byArtist],
    ) -> MenuFacts {
        var facts = MenuFixtures.openingFacts(for: .page(page))
        facts.page = MenuPageFact(itemCount: itemCount, sortOptions: sortOptions, sortOptionID: byAlbum.id)
        return facts
    }

    private static func pagePlan(
        _ page: MenuPage,
        at screen: MenuPlace.Screen,
        facts: MenuFacts? = nil,
    ) -> MenuPlan {
        MenuFixtures.plan(.page(page), at: screen, surface: .pageButton, facts: facts ?? pageFacts(for: page))
    }

    // MARK: Library pages

    @Test
    func `Albums: Import, Play, Sort By with the order in use ticked, Select and Refresh`() {
        let plan = Self.pagePlan(.albums, at: .albums)
        #expect(plan.outline == "[Import Songs…] [Play|Shuffle] [Sort By >] [Select|Refresh]")
        #expect(plan.outline(expandingSubmenus: true).contains("Sort By >{[Album✓|Artist]}"))
        #expect(plan.header == nil)
    }

    @Test
    func `Artists has no order and no Refresh`() {
        let plan = Self.pagePlan(.artists, at: .artists, facts: Self.pageFacts(for: .artists, sortOptions: []))
        #expect(plan.outline == "[Import Songs…] [Play|Shuffle] [Select]")
    }

    @Test
    func `Songs offers Refresh; one artist's songs import and refresh nothing`() {
        let all = Self.pagePlan(.songs(artistKey: nil), at: .songs(artistKey: nil))
        #expect(all.outline == "[Import Songs…] [Play|Shuffle] [Sort By >] [Select|Refresh]")

        let key = MenuFixtures.adele.key
        let scoped = Self.pagePlan(.songs(artistKey: key), at: .songs(artistKey: key))
        #expect(scoped.outline == "[Play|Shuffle] [Sort By >] [Select]")
    }

    @Test
    func `an empty list offers only what adds to it`() {
        let plan = Self.pagePlan(.albums, at: .albums, facts: Self.pageFacts(for: .albums, itemCount: 0, sortOptions: []))
        #expect(plan.outline == "[Import Songs…] [Refresh]")
    }

    @Test
    func `Playlists: New Playlist, New Random Playlist and Import, then Sort By and Select`() {
        let plan = Self.pagePlan(.playlists, at: .playlists)
        #expect(plan.outline == "[New Playlist…|New Random Playlist >|Import Playlist…] [Sort By >] [Select]")
        #expect(plan.outline(expandingSubmenus: true).contains(
            "New Random Playlist >{[16 Songs|25 Songs|36 Songs|64 Songs]}",
        ))
    }

    // MARK: Downloads

    @Test
    func `Downloads asks before it cancels them all (B8)`() throws {
        var facts = Self.pageFacts(for: .downloads)
        facts.downloads = MenuDownloadsFact(
            taskCount: 3,
            activeCount: 2,
            failedCount: 1,
            waitingForCellularCount: 1,
            concurrentDownloads: 3,
        )
        let plan = Self.pagePlan(.downloads, at: .downloads, facts: facts)
        #expect(plan.outline == """
        [Pause All] [Download All Using Cellular|Retry Failed] [Concurrent Downloads >] [Cancel All Downloads!⚠]
        """)
        #expect(plan.outline(expandingSubmenus: true).contains("Concurrent Downloads >{[1|2|3✓|4|5|6|7|8]}"))

        let cancel = MenuCatalogue.action(.cancelAllDownloads)
        let alert = try #require(cancel.confirmation?(facts, .page(.downloads)))
        #expect(alert.title == "Cancel All Downloads")
        #expect(alert.message == "Cancel all 3 downloads in the list? Songs already downloaded stay.")

        facts.downloads.isPausedAll = true
        #expect(Self.pagePlan(.downloads, at: .downloads, facts: facts).outline.hasPrefix("[Resume All]"))

        facts.downloads = MenuDownloadsFact()
        #expect(Self.pagePlan(.downloads, at: .downloads, facts: facts).outline == "[Concurrent Downloads >]")
    }

    // MARK: Selections

    @Test
    func `selected songs`() {
        // Rows of the Songs tab are library rows: each carries its file.
        let subject = MenuSubject.selection(.songs([MenuFixtures.hello, MenuFixtures.skyfall].map(MenuFixtures.libraryRow)))
        let plan = MenuFixtures.plan(subject, at: .songs(artistKey: nil), surface: .pageButton)
        #expect(plan.outline == """
        «2 Songs» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >] [Export] [Copy >] [Delete from Library!⚠]
        """)
        #expect(plan.outline(expandingSubmenus: true).contains("Copy >{[Song Names {Hello}|Artist Names {Adele}]}"))
    }

    @Test
    func `selected albums count the songs Delete removes`() throws {
        let albums = [MenuFixtures.album25, AlbumRef(id: "al2", title: "Skyfall", artistName: "Adele", origin: .library)]
        let subject = MenuSubject.selection(.albums(albums))
        let plan = MenuFixtures.plan(subject, at: .albums, surface: .pageButton, facts: MenuFixtures.openingFacts(for: subject))
        #expect(plan.outline == """
        «2 Albums» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >] [Export] [Copy >] [Delete from Library!⚠]
        """)

        // The alert counts the songs read before it shows, the ones deleted.
        let facts = MenuFixtures.listFacts()
        let alert = try #require(MenuCatalogue.action(.deleteFromLibrary).confirmation?(facts, subject))
        #expect(alert.message == "Delete 2 albums and their 2 songs? This cannot be undone.")
        let one = try #require(MenuCatalogue.action(.deleteFromLibrary).confirmation?(
            facts,
            .selection(.albums([MenuFixtures.album25])),
        ))
        #expect(one.message == "Delete \"25\" and its 2 songs? This cannot be undone.")
    }

    @Test
    func `selected artists play, add and copy, and delete nothing`() {
        let subject = MenuSubject.selection(.artists([MenuFixtures.adele]))
        let plan = MenuFixtures.plan(subject, at: .artists, surface: .pageButton, facts: MenuFixtures.openingFacts(for: subject))
        #expect(plan.outline == "«1 Artist» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >] [Copy >]")
        #expect(plan.outline(expandingSubmenus: true).contains("Copy >{[Artist Names {Adele}]}"))
    }

    @Test
    func `selected playlists leave Liked Songs out of Delete and say so (B6)`() throws {
        let subject = MenuSubject.selection(.playlists([MenuFixtures.mixID, MenuFixtures.likedID]))
        var facts = MenuFixtures.openingFacts(for: subject)
        // Only their count is read when the menu opens (review-p4 L7).
        facts.listSongCount = 1
        let plan = MenuFixtures.plan(subject, at: .playlists, surface: .pageButton, facts: facts)
        #expect(plan.outline == "«2 Playlists» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >] [Delete Playlist!⚠]")
        // The selected playlists are not offered to add to.
        #expect(plan.outline(expandingSubmenus: true).contains("Add to Playlist >{[Road Trip] [New Playlist…]}"))

        let alert = try #require(MenuCatalogue.action(.deletePlaylist).confirmation?(facts, subject))
        #expect(alert.message == "Delete \"Mix\"? Liked Songs stays. This cannot be undone.")

        let both = MenuSubject.selection(.playlists([MenuFixtures.mixID, MenuFixtures.roadTripID, MenuFixtures.likedID]))
        #expect(MenuFixtures.plan(both, at: .playlists, facts: facts).outline.contains("[Delete Playlists!⚠]"))
        let bothAlert = try #require(MenuCatalogue.action(.deletePlaylist).confirmation?(facts, both))
        #expect(bothAlert.message == "Delete 2 playlists? Liked Songs stays. This cannot be undone.")

        let likedOnly = MenuSubject.selection(.playlists([MenuFixtures.likedID]))
        #expect(!MenuFixtures.plan(likedOnly, at: .playlists, facts: facts).outline.contains("Delete"))

        // An empty Liked Songs alone has nothing to act on: the "…" offers
        // Select All instead of an empty menu.
        var emptyLiked = MenuFixtures.openingFacts(for: likedOnly)
        emptyLiked.page = MenuPageFact(itemCount: 3)
        #expect(MenuFixtures.plan(likedOnly, at: .playlists, surface: .pageButton, facts: emptyLiked).outline == "«1 Playlist» [Select All]")
    }

    @Test
    func `nothing selected offers Select All`() {
        let subject = MenuSubject.selection(.songs([]))
        var facts = MenuFixtures.facts()
        facts.page = MenuPageFact(itemCount: 5)
        #expect(MenuFixtures.plan(subject, at: .songs(artistKey: nil), surface: .pageButton, facts: facts).outline == "[Select All]")

        facts.page = MenuPageFact()
        #expect(MenuFixtures.plan(subject, at: .songs(artistKey: nil), surface: .pageButton, facts: facts).isEmpty)
    }

    @Test
    func `the selection header counts the rows`() {
        #expect(MenuPlanner.selectionHeader(.songs([MenuFixtures.hello])) == "1 Song")
        #expect(MenuPlanner.selectionHeader(.albums([MenuFixtures.album25, MenuFixtures.serverAlbum])) == "2 Albums")
        #expect(MenuPlanner.selectionHeader(.playlists([MenuFixtures.mixID])) == "1 Playlist")
        #expect(MenuPlanner.selectionHeader(.artists([MenuFixtures.adele, MenuFixtures.ed])) == "2 Artists")
    }

    // MARK: Playlist page

    @Test
    func `the playlist page adds Cover, Reorder Songs and Refresh to the playlist's menu`() {
        let mix = MenuSubject.playlist(MenuFixtures.mixID)
        var facts = MenuFixtures.openingFacts(for: mix, playlistSongs: [MenuFixtures.hello, MenuFixtures.skyfall])
        facts.page = MenuPageFact(itemCount: 2, hasCover: true, canRegenerateCover: true)

        let page = MenuFixtures.plan(mix, at: .playlist(id: MenuFixtures.mixID), surface: .pageButton, facts: facts)
        #expect(page.outline.contains("[Cover >] [Reorder Songs|Refresh]"), "\(page.outline)")
        #expect(page.outline(expandingSubmenus: true).contains(
            "Cover >{[Show Cover|Change Cover…|Regenerate Cover]}",
        ))

        facts.page.isReordering = true
        facts.page.hasCover = false
        let reordering = MenuFixtures.plan(mix, at: .playlist(id: MenuFixtures.mixID), surface: .pageButton, facts: facts)
        #expect(reordering.outline.contains("[Cover >] [Done|Refresh]"))
        #expect(reordering.outline(expandingSubmenus: true).contains("Show Cover⊘"))

        // A row of the playlist, and the playlist's row elsewhere, have none.
        let row = MenuFixtures.plan(mix, at: .playlists, facts: facts)
        #expect(!row.outline.contains("Cover"))
        #expect(!row.outline.contains("Reorder"))
    }

    // MARK: Recent searches

    @Test
    func `a recent search goes at once; Clear asks first`() throws {
        let history = MenuFixtures.plan(.searchHistory(query: "adele"), at: .search)
        #expect(history.outline == "[Remove!]")
        let swipe = MenuPlanner.swipeItem(MenuFixtures.request(.searchHistory(query: "adele"), at: .search, surface: .swipe), facts: MenuFixtures.facts())
        #expect(swipe?.action == .removeSearch)

        let clear = MenuFixtures.plan(.page(.search), at: .search)
        #expect(clear.outline == "[Clear⚠]")
        let alert = try #require(MenuCatalogue.action(.clearSearches).confirmation?(MenuFixtures.facts(), .page(.search)))
        #expect(alert.title == "Clear Recent Searches")
        #expect(alert.message == "Clear all recent searches?")
        #expect(alert.confirmTitle == "Clear")
        // It asks without being red (review-p4 L6); Delete is red.
        #expect(!alert.isDestructive)
        #expect(MenuAction.deleteConfirmation(MenuFixtures.facts(), .song(MenuFixtures.hello)).isDestructive)
    }
}

/// The page "…" verbs reach the screen through the host.
@Suite(.serialized)
@MainActor
struct MenuHostPageTests {
    @Test
    func `Sort By, Select and Select All go to the screen through the performer`() async throws {
        let controller = UIViewController()
        let performer = RecordingMenuPerformer()
        var facts = MenuFixtures.openingFacts(for: .page(.albums))
        facts.page = MenuPageFact(
            itemCount: 2,
            sortOptions: [MenuSortOption(id: "album", title: "Album", symbol: "square.stack")],
        )
        let host = MenuHost(
            environment: TestLibrarySandbox().makeEnvironment(),
            viewController: controller,
            place: MenuPlace(.albums),
            factsSource: FakeMenuFactsSource(quick: facts),
            performer: performer,
        )
        let request = host.makeRequest(.page(.albums), surface: .pageButton)
        let plan = MenuPlanner.plan(request, facts: facts)
        let sortPick = try #require(plan.sections.flatMap(\.self).compactMap { node -> MenuPlanItem? in
            guard case let .submenu(submenu) = node else { return nil }
            return submenu.sections.flatMap(\.self).first
        }.first)
        host.perform(sortPick, request: request, facts: facts)
        let selectPick = try #require(MenuFixtures.item(.select, in: plan))
        host.perform(selectPick, request: request, facts: facts)

        await waitUntil("both ran") { performer.calls.count == 2 }
        #expect(performer.calls == ["pageCommand sort(\"album\")", "pageCommand select"])
    }

    @Test
    func `Select mode's buttons are titled, and the page's More stays out of the overflow`() {
        let host = MenuHost(environment: TestLibrarySandbox().makeEnvironment(), viewController: UIViewController(), place: MenuPlace(.albums))
        let selection = host.selectionButton(.albums) { .albums([]) }
        #expect(selection.title == String(localized: "Selection Actions"))
        #expect(selection.accessibilityIdentifier == "albums.selectionActions")
        let done = host.doneButton(.albums)
        #expect(done.title == String(localized: "Done"))
        #expect(done.accessibilityIdentifier == "albums.done")
        let more = host.pageButton(.albums)
        #expect(more.accessibilityIdentifier == "albums.more")
    }

    @Test
    func `Clear Recent Searches asks with a button that is not red`() async throws {
        let controller = UIViewController()
        let performer = RecordingMenuPerformer()
        let host = MenuHost(
            environment: TestLibrarySandbox().makeEnvironment(),
            viewController: controller,
            place: MenuPlace(.search),
            factsSource: FakeMenuFactsSource(),
            performer: performer,
        )
        try await withWindow(showing: controller) { _ in
            #expect(host.performFirstOffered([.clearSearches], on: .page(.search)))
            await waitUntil("the alert shows") { controller.presentedViewController is UIAlertController }
            let alert = try #require(controller.presentedViewController as? UIAlertController)
            #expect(alert.actions.map(\.title) == [String(localized: "Cancel"), String(localized: "Clear")])
            #expect(alert.actions.map(\.style) == [.cancel, .default])
            await tap(String(localized: "Clear"), in: alert)
            await waitUntil("Clear ran") { !performer.calls.isEmpty }
            #expect(performer.calls == ["clearSearches"])
        }
    }

    /// Selected playlists' menu counts their songs when it opens, and maps
    /// none; Play and Add to Playlist read them when picked (review-p4 L7).
    @Test
    func `selected playlists read their songs only when an item is picked`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let store = environment.playlistStore
        let mix = store.createPlaylist(name: "Mix")
        let roadTrip = store.createPlaylist(name: "Road Trip")
        let target = store.createPlaylist(name: "Target")
        #expect(store.addSong(MenuFixtures.hello.playlistEntry, to: mix.id))
        #expect(store.addSong(MenuFixtures.skyfall.playlistEntry, to: roadTrip.id))
        let performer = RecordingMenuPerformer()
        let host = MenuHost(
            environment: environment,
            viewController: UIViewController(),
            place: MenuPlace(.playlists, isSelecting: true),
            performer: performer,
        )
        let request = host.makeRequest(.selection(.playlists([mix.id, roadTrip.id])), surface: .pageButton)

        let opened = host.factsSource.quickFacts(for: request)
        #expect(opened.listSongs.isEmpty)
        #expect(opened.listSongCount == 2)
        #expect(!opened.loaded.contains(.songs))
        let plan = MenuPlanner.plan(request, facts: opened)
        #expect(plan.outline.hasPrefix("«2 Playlists» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >]"), "\(plan.outline)")

        let play = try #require(MenuFixtures.item(.play, in: plan))
        host.perform(play, request: request, facts: opened)
        await waitUntil("Play read the songs") { performer.calls.count == 1 }
        #expect(performer.calls == ["playList play t1,t2"])

        let addToTarget = try #require(plan.sections.joined().lazy.compactMap { node -> MenuPlanItem? in
            guard case let .submenu(submenu) = node else { return nil }
            return submenu.sections.joined().first { $0.argument == .playlist(target.id) }
        }.first)
        host.perform(addToTarget, request: request, facts: opened)
        await waitUntil("Add to Playlist read the songs") { performer.calls.count == 2 }
        #expect(performer.calls.last == "addToPlaylist t1,t2 \(target.id.uuidString)")
        withExtendedLifetime(sandbox) {}
    }
}

/// An album means the same songs wherever it is added from (review-p3 L2).
@MainActor
struct MenuAlbumSongSetTests {
    private let libraryAlbum = AlbumRef(id: "900", title: "Skyfall", artistName: "Adele", origin: .library)

    @Test
    func `adding a library album the server knows reads the server's tracks first`() {
        let subject = MenuSubject.album(libraryAlbum)
        let request = MenuFixtures.request(subject, at: .albums)
        #expect(MenuHost.kindsToLoad(before: .addToPlaylist, request: request).contains(.serverTracks))
        #expect(MenuHost.kindsToLoad(before: .saveAsPlaylist, request: request).contains(.serverTracks))
        #expect(!MenuHost.kindsToLoad(before: .play, request: request).contains(.serverTracks))
    }

    @Test
    func `a partly downloaded album adds its whole track list, or its own songs offline`() {
        let downloaded = MenuFixtures.skyfall
        let missing = SongRef(trackID: "t9", title: "Hometown Glory", artistName: "Adele", albumID: "900", albumTitle: "Skyfall")
        let online = MenuFacts(
            loaded: FactKind.quick.union([.songs, .downloaded, .serverTracks]),
            downloadedTrackIDs: [downloaded.trackID],
            listSongs: [downloaded],
            serverTracks: MenuServerTracksFact(songs: [downloaded, missing], notDownloaded: [missing]),
        )
        let offline = MenuFacts(
            loaded: FactKind.quick.union([.songs, .downloaded, .serverTracks]),
            downloadedTrackIDs: [downloaded.trackID],
            listSongs: [downloaded],
        )
        for (facts, expected) in [(online, ["t2", "t9"]), (offline, ["t2"])] {
            let invocation = MenuInvocation(
                action: .saveAsPlaylist,
                subject: .album(libraryAlbum),
                place: MenuPlace(.albums),
                argument: .none,
                facts: facts,
                performer: RecordingMenuPerformer(),
            )
            #expect(MenuAction.songsToAdd(invocation).map(\.trackID) == expected)
        }
    }
}
