import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// Album, artist and playlist menus as outlines (plan §4.5 to §4.7), in the
/// notation of `MenuPlannerTests`.
@Suite(.serialized)
@MainActor
struct MenuListPlannerTests {
    private let album = MenuSubject.album(MenuFixtures.album25)
    private let serverAlbum = MenuSubject.album(MenuFixtures.serverAlbum)
    private let adele = MenuSubject.artist(MenuFixtures.adele)
    private let mix = MenuSubject.playlist(MenuFixtures.mixID)

    // MARK: Album

    @Test
    func `a library album opens with its songs unread`() {
        let plan = MenuFixtures.plan(album, at: .albums, facts: MenuFixtures.openingFacts(for: album))
        #expect(plan.outline == """
        «25» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >|Save as Playlist|Download All Songs ⏳] \
        [Go to Artist ⏳] [Export|Export Lyrics] [Copy >] [Delete from Library!⚠]
        """)
        #expect(!plan.outline.contains("Open"))
    }

    @Test
    func `a library album once its songs, owners and server tracks are read`() {
        let extra = SongRef(trackID: "t3", title: "Water", artistName: "Adele", albumID: "al1")
        let facts = MenuFixtures.listFacts(
            serverTracks: [MenuFixtures.hello, MenuFixtures.skyfall, extra],
            owners: [MenuFixtures.adele],
        )
        let plan = MenuFixtures.plan(album, at: .albums, facts: facts)
        #expect(plan.outline == """
        «25» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >|Save as Playlist|Download All Songs] \
        [Go to Artist] [Export|Export Lyrics] [Copy >] [Delete from Library!⚠]
        """)
        #expect(MenuFixtures.item(.goToArtist, in: plan)?.argument == .artist(MenuFixtures.adele))
        #expect(plan.outline(expandingSubmenus: true).contains(
            "Copy >{[Album Name {25}|Artist Name {Adele}|All Song Names] [Album ID {al1}]}",
        ))
    }

    @Test
    func `Download All Songs greys out as All Downloaded, offline, and hides for imported albums`() {
        let all = MenuFixtures.plan(
            album,
            at: .albums,
            facts: MenuFixtures.listFacts(serverTracks: [MenuFixtures.hello, MenuFixtures.skyfall]),
        )
        #expect(all.outline.contains("[Add to Playlist >|Save as Playlist|All Downloaded⊘]"))

        let offline = MenuFixtures.plan(
            album,
            at: .albums,
            facts: MenuFixtures.listFacts(downloaded: ["t1"], serverTracks: [MenuFixtures.hello, MenuFixtures.skyfall], offline: true),
        )
        #expect(offline.outline.contains("[Add to Playlist >|Save as Playlist|Download All Songs⊘]"))

        let imported = MenuFixtures.plan(album, at: .albums, facts: MenuFixtures.listFacts(serverTracks: nil))
        #expect(imported.outline.contains("[Add to Playlist >|Save as Playlist] "))
    }

    @Test
    func `a compilation and the page's own artist have no Go to Artist`() {
        let compilation = MenuFixtures.plan(album, at: .albums, facts: MenuFixtures.listFacts(owners: [MenuFixtures.variousArtists]))
        #expect(!compilation.outline.contains("Go to Artist"))

        let onOwnPage = MenuFixtures.plan(
            album,
            at: .artist(key: MenuFixtures.adele.key),
            facts: MenuFixtures.listFacts(owners: [MenuFixtures.adele]),
        )
        #expect(!onOwnPage.outline.contains("Go to Artist"))

        let guest = MenuFixtures.plan(
            album,
            at: .artist(key: MenuFixtures.ed.key),
            facts: MenuFixtures.listFacts(owners: [MenuFixtures.adele]),
        )
        #expect(guest.outline.contains("[Go to Artist]"))
    }

    @Test
    func `a server album has no Export, and its Delete waits for its downloaded songs`() {
        let plan = MenuFixtures.plan(serverAlbum, at: .search, facts: MenuFixtures.openingFacts(for: serverAlbum))
        #expect(plan.outline == """
        «Skyfall» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >|Save as Playlist|Download All Songs ⏳] \
        [Go to Artist ⏳] [Copy >] [Delete from Library ⏳]
        """)
    }

    @Test
    func `an album of one song gets no song actions`() {
        let plan = MenuFixtures.plan(album, at: .albums, facts: MenuFixtures.listFacts(songs: [MenuFixtures.hello]))
        let titles = plan.sections.flatMap(\.self).flatMap { node -> [String] in
            switch node {
            case let .item(item):
                [item.title]
            case let .submenu(submenu):
                [submenu.title] + submenu.sections.flatMap(\.self).map(\.title)
            case let .pending(_, title):
                [title]
            }
        }
        // Liked Songs in Add to Playlist is a playlist, not Like.
        #expect(titles.contains("Liked Songs"))
        for title in ["Like", "Go to Album", "Download", "Reload Lyrics", "Repair Album Artwork", "Song ID"] {
            #expect(!titles.contains(title), "\(title)")
        }
    }

    // MARK: Artist

    @Test
    func `an artist's play items wait for its songs`() {
        let plan = MenuFixtures.plan(adele, at: .artists, facts: MenuFixtures.openingFacts(for: adele))
        #expect(plan.outline == """
        «Adele» [Play ⏳|Shuffle ⏳|Play Next ⏳|Add to Queue ⏳] [Add to Playlist >] [Copy Artist Name]
        """)
        // Add to Playlist does not wait: its submenu is there at once, one
        // pick per playlist, and the pick reads the songs (review-p3 H1).
        #expect(plan.outline(expandingSubmenus: true).contains(
            "Add to Playlist >{[Liked Songs|Mix|Road Trip] [New Playlist…]}",
        ))
        #expect(MenuCatalogue.action(.addToPlaylist).needs(for: adele) == [.playlists])
        #expect(MenuCatalogue.action(.play).needs(for: adele).contains(.songs))
    }

    @Test
    func `an artist with downloaded songs, and one with none`() {
        let downloaded = MenuFixtures.plan(adele, at: .artists, facts: MenuFixtures.listFacts())
        #expect(downloaded.outline == "«Adele» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >] [Copy Artist Name]")
        #expect(downloaded.outline(expandingSubmenus: true).contains(
            "Add to Playlist >{[Liked Songs|Mix|Road Trip] [New Playlist…]}",
        ))

        // A server artist (Search) has no songs here.
        let none = MenuFixtures.plan(adele, at: .search, facts: MenuFixtures.listFacts(songs: [], downloaded: []))
        #expect(none.outline == "«Adele» [Copy Artist Name]")
    }

    // MARK: Playlist

    @Test
    func `a playlist with songs`() {
        let facts = MenuFixtures.listFacts(serverTracks: [MenuFixtures.hello, MenuFixtures.skyfall])
        let plan = MenuFixtures.plan(mix, at: .playlists, facts: facts)
        #expect(plan.outline == """
        «Mix» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >|All Downloaded⊘] \
        [Share Playlist|Rename…|Duplicate] [Copy >] [Clear Playlist!⚠|Delete Playlist!⚠]
        """)
        // Add to Playlist replaces Merge Into… and leaves the playlist out.
        #expect(plan.outline(expandingSubmenus: true).contains(
            "Add to Playlist >{[Liked Songs|Road Trip] [New Playlist…]}",
        ))
        #expect(plan.outline(expandingSubmenus: true).contains("Copy >{[Playlist Name {Mix}|All Song Names {Hello}]}"))
    }

    @Test
    func `a playlist opens without reading which songs are here, and Download All waits (review-p3 M1)`() {
        let opening = MenuFixtures.openingFacts(for: mix, playlistSongs: [MenuFixtures.hello, MenuFixtures.skyfall])
        #expect(!opening.loaded.contains(.downloaded))
        let plan = MenuFixtures.plan(mix, at: .playlists, facts: opening)
        #expect(plan.outline == """
        «Mix» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >|Download All Songs ⏳] \
        [Share Playlist|Rename…|Duplicate] [Copy >] [Clear Playlist!⚠|Delete Playlist!⚠]
        """)
    }

    @Test
    func `a playlist has no Download All without a server (review-p3 M2)`() {
        // The facts leave the server's tracks out when no server is set.
        let plan = MenuFixtures.plan(mix, at: .playlists, facts: MenuFixtures.listFacts(serverTracks: nil))
        #expect(!plan.outline.contains("Download All"))
        #expect(!plan.outline.contains("All Downloaded"))
    }

    @Test
    func `a playlist with duplicates offers to remove them, asking first`() {
        let plan = MenuFixtures.plan(mix, at: .sidebar, facts: MenuFixtures.listFacts(duplicates: 2))
        #expect(plan.outline.contains("[Share Playlist|Rename…|Duplicate] [Remove Duplicates⚠] [Copy >]"))
    }

    @Test
    func `an empty playlist keeps what needs no songs`() {
        let plan = MenuFixtures.plan(mix, at: .playlists, facts: MenuFixtures.listFacts(songs: [], downloaded: [], serverTracks: []))
        #expect(plan.outline == """
        «Mix» [Share Playlist|Rename…|Duplicate] [Copy >] [Delete Playlist!⚠]
        """)
    }

    @Test
    func `Liked Songs gets everything but Rename and Delete`() {
        let liked = MenuSubject.playlist(MenuFixtures.likedID)
        let plan = MenuFixtures.plan(liked, at: .playlists, facts: MenuFixtures.listFacts(serverTracks: []))
        #expect(plan.outline == """
        «Liked Songs» [Play|Shuffle|Play Next|Add to Queue] [Add to Playlist >] \
        [Share Playlist|Duplicate] [Copy >] [Clear Playlist!⚠]
        """)
        #expect(plan.outline(expandingSubmenus: true).contains("Add to Playlist >{[Mix|Road Trip] [New Playlist…]}"))
    }

    @Test
    func `a playlist swipes to Delete, never Clear, and an album to Delete`() {
        let playlistSwipe = MenuPlanner.swipeItem(
            MenuFixtures.request(mix, at: .playlists, surface: .swipe),
            facts: MenuFixtures.listFacts(),
        )
        #expect(playlistSwipe?.action == .deletePlaylist)
        #expect(playlistSwipe?.shortTitle == String(localized: "Delete"))
        // Liked Songs cannot be deleted, so its row has no swipe.
        let likedSwipe = MenuPlanner.swipeItem(
            MenuFixtures.request(.playlist(MenuFixtures.likedID), at: .playlists, surface: .swipe),
            facts: MenuFixtures.listFacts(),
        )
        #expect(likedSwipe == nil)

        let albumSwipe = MenuPlanner.swipeItem(
            MenuFixtures.request(album, at: .albums, surface: .swipe),
            facts: MenuFixtures.openingFacts(for: album),
        )
        #expect(albumSwipe?.action == .deleteFromLibrary)
        #expect(albumSwipe?.shortTitle == String(localized: "Delete"))
    }

    // MARK: What a pick does

    private func run(
        _ id: MenuActionID,
        on subject: MenuSubject,
        facts: MenuFacts = MenuFixtures.listFacts(),
        argument: MenuArgument = .none,
    ) async -> [String] {
        let performer = RecordingMenuPerformer()
        let invocation = MenuInvocation(
            action: id,
            subject: subject,
            place: MenuPlace(.albums),
            argument: argument,
            facts: facts,
            performer: performer,
        )
        await MenuCatalogue.action(id).perform(invocation)
        return performer.calls
    }

    @Test
    func `list picks act on the list's songs`() async {
        #expect(await run(.play, on: album) == ["playList play t1,t2"])
        #expect(await run(.shuffle, on: adele) == ["playList shuffle t1,t2"])
        #expect(await run(.playNext, on: mix) == ["playList next t1,t2"])
        #expect(await run(.addToQueue, on: album) == ["playList queue t1,t2"])
        #expect(await run(.addToPlaylist, on: mix, argument: .playlist(MenuFixtures.roadTripID))
            == ["addToPlaylist t1,t2 \(MenuFixtures.roadTripID.uuidString)"])
        #expect(await run(.saveAsPlaylist, on: album) == ["saveAsPlaylist t1,t2 named 25"])
        #expect(await run(.copySongNames, on: album) == ["copy Hello\nSkyfall"])
        #expect(await run(.copyArtistName, on: adele) == ["copy Adele"])
        #expect(await run(.export, on: album, facts: MenuFixtures.listFacts(downloaded: ["t2"])) == ["export t2"])
        #expect(await run(.deleteFromLibrary, on: album) == ["deleteFromLibrary t1,t2"])
        // A library album goes whole, a row whose file is missing too, and
        // its question counts that row (review-p3 M5): its rows carry their
        // files.
        let fileMissing = MenuFixtures.listFacts(
            songs: [MenuFixtures.hello, MenuFixtures.skyfall].map(MenuFixtures.libraryRow),
            downloaded: ["t1"],
        )
        #expect(await run(.deleteFromLibrary, on: album, facts: fileMissing) == ["deleteFromLibrary t1,t2"])
        #expect(MenuCatalogue.action(.deleteFromLibrary).confirmation?(fileMissing, album).message
            == "Delete \"25\" and its 2 songs? This cannot be undone.")
    }

    @Test
    func `New Playlist… starts with the album, the artist or the playlist's copy name`() async {
        #expect(await run(.newPlaylist, on: album) == ["addToNewPlaylist t1,t2 named 25"])
        #expect(await run(.newPlaylist, on: adele) == ["addToNewPlaylist t1,t2 named Adele"])
        #expect(await run(.newPlaylist, on: mix) == ["addToNewPlaylist t1,t2 named Mix Copy"])
        #expect(await run(.newPlaylist, on: .song(MenuFixtures.hello), facts: MenuFixtures.facts()) == ["addToNewPlaylist t1 named "])
    }

    @Test
    func `Download All Songs fetches only the songs not here`() async {
        let facts = MenuFixtures.listFacts(downloaded: ["t1"], serverTracks: [MenuFixtures.hello, MenuFixtures.skyfall])
        #expect(await run(.downloadAll, on: album, facts: facts) == ["downloadAll t2 album al1"])
        #expect(await run(.downloadAll, on: mix, facts: facts) == ["downloadAll t2 album -"])
    }

    @Test
    func `playlist picks name their playlist`() async {
        let id = MenuFixtures.mixID.uuidString
        #expect(await run(.sharePlaylist, on: mix) == ["sharePlaylist \(id)"])
        #expect(await run(.renamePlaylist, on: mix) == ["renamePlaylist \(id)"])
        #expect(await run(.duplicatePlaylist, on: mix) == ["duplicatePlaylist \(id)"])
        #expect(await run(.removeDuplicates, on: mix) == ["removeDuplicates \(id)"])
        #expect(await run(.clearPlaylist, on: mix) == ["clearPlaylist \(id)"])
        #expect(await run(.deletePlaylist, on: mix) == ["deletePlaylist \(id)"])
    }

    @Test
    func `confirmations name the album or the playlist`() {
        let facts = MenuFixtures.listFacts(duplicates: 2)
        let deleteAlbum = MenuCatalogue.action(.deleteFromLibrary).confirmation?(facts, album)
        #expect(deleteAlbum?.title == String(localized: "Delete from Library"))
        #expect(deleteAlbum?.message == "Delete \"25\" and its 2 songs? This cannot be undone.")
        #expect(deleteAlbum?.confirmTitle == String(localized: "Delete from Library"))

        let one = MenuFixtures.listFacts(songs: [MenuFixtures.hello])
        #expect(MenuCatalogue.action(.deleteFromLibrary).confirmation?(one, album).message
            == "Delete \"25\" and its song? This cannot be undone.")

        let deletePlaylist = MenuCatalogue.action(.deletePlaylist).confirmation?(facts, mix)
        #expect(deletePlaylist?.message == "Delete \"Mix\"? This cannot be undone.")
        #expect(deletePlaylist?.confirmTitle == String(localized: "Delete Playlist"))

        let clear = MenuCatalogue.action(.clearPlaylist).confirmation?(facts, mix)
        #expect(clear?.message == "Remove all songs from \"Mix\"? This cannot be undone.")

        let duplicates = MenuCatalogue.action(.removeDuplicates).confirmation?(facts, mix)
        #expect(duplicates?.message == "Remove 2 duplicate songs from \"Mix\"? The first added copy of each song is kept.")
    }
}
