import Foundation
@testable import MuseAmp
import Testing
import UIKit

/// Each place's song menu as an outline string (plan §4).
///
/// `«…»` header, `[…]` section, `!` red, `⚠` asks first, `⊘` disabled,
/// `{…}` subtitle, `>` submenu, `⏳` waits for artist credits.
@Suite(.serialized)
@MainActor
struct MenuPlannerTests {
    private let hello = MenuSubject.song(MenuFixtures.hello)

    // MARK: Song rows

    @Test
    func `a downloaded song in Songs`() {
        let plan = MenuFixtures.plan(hello, at: .songs(artistKey: nil))
        #expect(plan.outline == """
        «Hello» [Play|Play Next|Add to Queue|Like] [Add to Playlist >|Go to Album|Go to Artist ⏳] \
        [Export|Export Lyrics|Reload Lyrics] [Copy >] [Repair Album Artwork] [Delete from Library!⚠]
        """)
    }

    @Test
    func `credits make Go to Artist one action for one artist and a submenu for two`() {
        let one = MenuFixtures.plan(hello, at: .songs(artistKey: nil), facts: MenuFixtures.facts(credits: [MenuFixtures.adele]))
        #expect(one.outline.contains("[Add to Playlist >|Go to Album|Go to Artist] "))
        #expect(MenuFixtures.item(.goToArtist, in: one)?.argument == .artist(MenuFixtures.adele))

        let two = MenuFixtures.plan(
            hello,
            at: .songs(artistKey: nil),
            facts: MenuFixtures.facts(credits: [MenuFixtures.adele, MenuFixtures.ed]),
        )
        #expect(two.outline(expandingSubmenus: true).contains("Go to Artist >{[Adele|Ed Sheeran]}"))

        // The main artist is the plain choice; a playlist never is.
        let submenus = two.sections.joined().compactMap { node -> MenuPlanSubmenu? in
            guard case let .submenu(submenu) = node else {
                return nil
            }
            return submenu
        }
        #expect(submenus.first { $0.action == .goToArtist }?.firstPickIsDefault == true)
        #expect(submenus.first { $0.action == .addToPlaylist }?.firstPickIsDefault == false)
    }

    @Test
    func `an artist's song list leaves that artist out of Go to Artist`() {
        let place = MenuPlace.Screen.songs(artistKey: MenuFixtures.adele.key)
        let alone = MenuFixtures.plan(hello, at: place, facts: MenuFixtures.facts(credits: [MenuFixtures.adele]))
        #expect(alone.outline.contains("[Add to Playlist >|Go to Album] "))

        let duet = MenuFixtures.plan(hello, at: place, facts: MenuFixtures.facts(credits: [MenuFixtures.adele, MenuFixtures.ed]))
        #expect(duet.outline.contains("[Add to Playlist >|Go to Album|Go to Artist] "))
        #expect(MenuFixtures.item(.goToArtist, in: duet)?.argument == .artist(MenuFixtures.ed))
    }

    @Test
    func `a song on its album's page`() {
        let plan = MenuFixtures.plan(hello, at: .album(id: "al1"))
        #expect(plan.outline == """
        «Hello» [Play|Play Next|Add to Queue|Like] [Add to Playlist >|Go to Artist ⏳] \
        [Export|Export Lyrics|Reload Lyrics] [Copy >] [Repair Album Artwork] [Delete from Library!⚠]
        """)
    }

    @Test
    func `a song on its artist's page`() {
        let plan = MenuFixtures.plan(
            hello,
            at: .artist(key: MenuFixtures.adele.key),
            facts: MenuFixtures.facts(credits: [MenuFixtures.adele]),
        )
        #expect(plan.outline == """
        «Hello» [Play|Play Next|Add to Queue|Like] [Add to Playlist >|Go to Album] \
        [Export|Export Lyrics|Reload Lyrics] [Copy >] [Repair Album Artwork] [Delete from Library!⚠]
        """)
    }

    @Test
    func `a playlist row can leave the playlist and skips it in Add to Playlist`() {
        var row = MenuFixtures.hello
        row.entryID = "e1"
        let plan = MenuFixtures.plan(.song(row), at: .playlist(id: MenuFixtures.mixID))
        #expect(plan.outline == """
        «Hello» [Play|Play Next|Add to Queue|Like] [Add to Playlist >|Go to Album|Go to Artist ⏳] \
        [Export|Export Lyrics|Reload Lyrics] [Copy >] [Repair Album Artwork] \
        [Remove from Playlist!⚠|Delete from Library!⚠]
        """)
        #expect(plan.outline(expandingSubmenus: true).contains(
            "Add to Playlist >{[Liked Songs|Road Trip] [New Playlist…]}",
        ))
    }

    @Test
    func `a server song in Search offers Download instead of the file actions`() {
        // Reload Lyrics too needs the file: nothing shows a song's lyrics
        // before it is downloaded, and a download fetches them (L7).
        let plan = MenuFixtures.plan(hello, at: .search, facts: MenuFixtures.facts(downloaded: false, repairable: false))
        #expect(plan.outline == """
        «Hello» [Play|Play Next|Add to Queue|Like] [Add to Playlist >|Download|Go to Album|Go to Artist ⏳] \
        [Copy >]
        """)
    }

    @Test
    func `a Search lyric result leads with its line`() {
        let line = LyricLineRef(song: MenuFixtures.hello, time: 12, text: "Hello, it's me")
        let plan = MenuFixtures.plan(.lyricLine(line), at: .search)
        #expect(plan.outline == """
        «Hello» [Play from Here {0:12}|Copy Line] [Play|Play Next|Add to Queue|Like] \
        [Add to Playlist >|Go to Album|Go to Artist ⏳] [Export|Export Lyrics|Reload Lyrics] [Copy >] \
        [Repair Album Artwork] [Delete from Library!⚠]
        """)
    }

    @Test
    func `Now Playing lyric lines keep their own menu for now`() {
        let line = LyricLineRef(song: MenuFixtures.hello, time: 12, text: "Hello, it's me")
        #expect(MenuFixtures.plan(.lyricLine(line), at: .lyrics).isEmpty)
    }

    @Test
    func `the playing song in the mini player and Now Playing`() {
        let expected = """
        «Hello» [Like] [Add to Playlist >|Go to Album|Go to Artist ⏳] [Show Lyrics|Show Playback Queue] \
        [Export|Export Lyrics|Reload Lyrics] [Copy >] [Repair Album Artwork]
        """
        #expect(MenuFixtures.plan(hello, at: .miniPlayer).outline == expected)
        #expect(MenuFixtures.plan(hello, at: .nowPlaying, surface: .pageButton).outline == expected)
        #expect(MenuFixtures.plan(hello, at: .miniPlayer, facts: MenuFixtures.facts(liked: true)).outline
            .hasPrefix("«Hello» [Unlike] "))
    }

    // MARK: Queue and downloads

    @Test
    func `queue rows before, at and after the playing one`() {
        let facts = MenuFixtures.facts(playerIndex: 3)
        let played = MenuFixtures.plan(.queueItem(index: 1, song: MenuFixtures.hello), at: .queue, facts: facts)
        let playing = MenuFixtures.plan(.queueItem(index: 3, song: MenuFixtures.hello), at: .queue, facts: facts)
        let upcoming = MenuFixtures.plan(.queueItem(index: 5, song: MenuFixtures.hello), at: .queue, facts: facts)

        let middle = "[Like|Add to Playlist >|Go to Album|Go to Artist ⏳] [Copy >]"
        #expect(played.outline == "«Hello» [Play from Here|Play Next] \(middle)")
        #expect(playing.outline == "«Hello» [Play from Beginning] \(middle) [Remove from Queue!]")
        #expect(upcoming.outline == "«Hello» [Play from Here] \(middle) [Remove from Queue!]")
    }

    @Test
    func `a Downloads row by the task's state`() {
        let download = MenuSubject.download(trackID: "t1")
        let middle = "[Like|Add to Playlist >|Go to Album|Go to Artist ⏳] [Copy >] [Cancel Download!]"
        let failed = MenuFixtures.plan(download, at: .downloads, facts: MenuFixtures.facts(downloaded: false, download: .failed))
        let cellular = MenuFixtures.plan(
            download,
            at: .downloads,
            facts: MenuFixtures.facts(downloaded: false, download: .waitingForCellular),
        )
        let active = MenuFixtures.plan(download, at: .downloads, facts: MenuFixtures.facts(downloaded: false, download: .active))

        #expect(failed.outline == "«Hello» [Retry Download] \(middle)")
        #expect(cellular.outline == "«Hello» [Allow Cellular Download] \(middle)")
        #expect(active.outline == "«Hello» \(middle)")
    }

    // MARK: Submenus, swipes, surfaces

    @Test
    func `Copy offers the names, then the IDs`() {
        let plan = MenuFixtures.plan(hello, at: .songs(artistKey: nil))
        #expect(plan.outline(expandingSubmenus: true).contains(
            "Copy >{[Song Name {Hello}|Artist Name {Adele}|Album Name {25}] [Song ID {t1}|Album ID {al1}]}",
        ))
        #expect(MenuFixtures.item(.copy, in: plan)?.argument == .text("Hello"))
    }

    @Test
    func `the swipe is the first red action with its short title`() {
        var row = MenuFixtures.hello
        row.entryID = "e1"
        let song = MenuPlanner.swipeItem(MenuFixtures.request(hello, at: .songs(artistKey: nil)), facts: MenuFixtures.facts())
        let playlistRow = MenuPlanner.swipeItem(
            MenuFixtures.request(.song(row), at: .playlist(id: MenuFixtures.mixID)),
            facts: MenuFixtures.facts(),
        )
        let queueRow = MenuPlanner.swipeItem(
            MenuFixtures.request(.queueItem(index: 5, song: MenuFixtures.hello), at: .queue),
            facts: MenuFixtures.facts(playerIndex: 3),
        )
        let serverSong = MenuPlanner.swipeItem(
            MenuFixtures.request(hello, at: .search),
            facts: MenuFixtures.facts(downloaded: false),
        )

        #expect(song?.action == .deleteFromLibrary)
        #expect(song?.shortTitle == String(localized: "Delete"))
        #expect(song?.confirms == true)
        #expect(playlistRow?.action == .removeFromPlaylist)
        #expect(playlistRow?.shortTitle == String(localized: "Remove"))
        #expect(queueRow?.action == .removeFromQueue)
        #expect(queueRow?.confirms == false)
        #expect(serverSong == nil)
    }

    @Test
    func `only long-press menus and page buttons carry a header`() {
        #expect(MenuFixtures.plan(hello, at: .search, surface: .swipe).header == nil)
        #expect(MenuFixtures.plan(hello, at: .search, surface: .accessibility).header == nil)
        #expect(MenuFixtures.plan(hello, at: .search, surface: .pageButton).header == "Hello")
    }

    @Test
    func `a pending item resolves once credits are loaded`() {
        let request = MenuFixtures.request(hello, at: .songs(artistKey: nil))
        let pending = MenuPlanner.nodes(for: [.goToArtist], request: request, facts: MenuFixtures.facts())
        #expect(pending == [.pending(.goToArtist, title: String(localized: "Go to Artist"))])

        let resolved = MenuPlanner.nodes(
            for: [.goToArtist],
            request: request,
            facts: MenuFixtures.facts().merging(MenuFacts(loaded: [.credits], credits: ["t1": [MenuFixtures.ed]])),
        )
        guard case let .item(item) = resolved.first else {
            Issue.record("Go to Artist did not resolve to an action: \(resolved)")
            return
        }
        #expect(item.argument == .artist(MenuFixtures.ed))
        #expect(item.title == String(localized: "Go to Artist"))
    }

    @Test
    func `pages and selections have no song menu yet`() {
        #expect(MenuFixtures.plan(.page(.albums), at: .albums).isEmpty)
        #expect(MenuFixtures.plan(.selection(.songs([MenuFixtures.hello])), at: .songs(artistKey: nil)).isEmpty)
    }

    @Test
    func `the menu identifier is the subject`() {
        var row = MenuFixtures.hello
        row.entryID = "e1"
        let id = MenuItemID(.song(row))
        #expect(id.rawValue == "song:t1:e1")
        #expect(MenuItemID(identifier: id.identifier) == id)
        #expect(MenuItemID(.queueItem(index: 4, song: row)).rawValue == "queue:4:t1")
        #expect(MenuItemID(identifier: IndexPath(row: 0, section: 0) as NSIndexPath) == nil)
    }
}

/// When an action shows, greys out or hides.
@Suite(.serialized)
@MainActor
struct MenuAvailabilityTests {
    private let hello = MenuSubject.song(MenuFixtures.hello)

    @Test
    func `Download greys out offline and needs an album`() {
        let offline = MenuFixtures.plan(hello, at: .search, facts: MenuFixtures.facts(downloaded: false, offline: true))
        #expect(MenuFixtures.item(.download, in: offline)?.isDisabled == true)
        #expect(offline.outline.contains("|Download⊘|"))

        var single = MenuFixtures.hello
        single.albumID = nil
        let noAlbum = MenuFixtures.plan(.song(single), at: .search, facts: MenuFixtures.facts(downloaded: false))
        #expect(MenuFixtures.item(.download, in: noAlbum) == nil)
    }

    @Test
    func `the file actions need the file`() {
        let plan = MenuFixtures.plan(hello, at: .songs(artistKey: nil), facts: MenuFixtures.facts(downloaded: false))
        for action: MenuActionID in [.export, .exportLyrics, .deleteFromLibrary] {
            #expect(MenuFixtures.item(action, in: plan) == nil, "\(action.rawValue)")
        }
    }

    @Test
    func `the playing song is never deleted from the mini player or Now Playing`() {
        for screen: MenuPlace.Screen in [.miniPlayer, .nowPlaying] {
            #expect(MenuFixtures.item(.deleteFromLibrary, in: MenuFixtures.plan(hello, at: screen)) == nil)
        }
        #expect(MenuFixtures.item(.deleteFromLibrary, in: MenuFixtures.plan(hello, at: .search)) != nil)
    }

    @Test
    func `Show Lyrics and Show Playback Queue belong to the playing song`() {
        let elsewhere = MenuFixtures.plan(hello, at: .songs(artistKey: nil))
        #expect(MenuFixtures.item(.showLyrics, in: elsewhere) == nil)
        #expect(MenuFixtures.item(.showQueue, in: elsewhere) == nil)
    }

    @Test
    func `Like turns into Unlike for a liked song`() {
        let liked = MenuFixtures.plan(hello, at: .songs(artistKey: nil), facts: MenuFixtures.facts(liked: true))
        let item = MenuFixtures.item(.like, in: liked)
        #expect(item?.title == String(localized: "Unlike"))
        #expect(item?.symbol == "heart.slash")
    }

    @Test
    func `a playlist that already holds the song stays enabled and adds another copy`() async {
        let plan = MenuFixtures.plan(hello, at: .songs(artistKey: nil))
        let picks = plan.sections.flatMap(\.self).compactMap { node -> [MenuPlanItem]? in
            guard case let .submenu(submenu) = node, submenu.action == .addToPlaylist else {
                return nil
            }
            return submenu.sections.flatMap(\.self)
        }.flatMap(\.self)
        #expect(picks.map(\.title) == ["Liked Songs", "Mix", "Road Trip", String(localized: "New Playlist…")])
        #expect(picks.allSatisfy { !$0.isDisabled && $0.subtitle == nil })
        #expect(picks.last?.action == .newPlaylist)
        #expect(picks.first?.argument == .playlist(MenuFixtures.likedID))

        // Picking Road Trip, which holds Hello already, adds it again.
        let roadTrip = picks.first { $0.argument == .playlist(MenuFixtures.roadTripID) }
        let performer = RecordingMenuPerformer()
        if let roadTrip {
            await MenuCatalogue.action(roadTrip.action).perform(MenuInvocation(
                action: roadTrip.action,
                subject: hello,
                place: MenuPlace(.songs(artistKey: nil)),
                argument: roadTrip.argument,
                facts: MenuFixtures.facts(),
                performer: performer,
            ))
        }
        #expect(performer.calls == ["addToPlaylist t1 \(MenuFixtures.roadTripID.uuidString)"])
    }

    @Test
    func `Remove from Playlist needs the playlist row`() {
        let plan = MenuFixtures.plan(hello, at: .playlist(id: MenuFixtures.mixID))
        #expect(MenuFixtures.item(.removeFromPlaylist, in: plan) == nil)
    }

    @Test
    func `Repair needs a song the server knows`() {
        let plan = MenuFixtures.plan(hello, at: .songs(artistKey: nil), facts: MenuFixtures.facts(repairable: false))
        #expect(MenuFixtures.item(.repairArtwork, in: plan) == nil)
    }
}
