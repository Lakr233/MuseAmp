//
//  ArtistNavigationTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

/// Go to Artist (UI 9), the artist page's place in navigation, and the
/// Artists destination (UI 2.2).
@MainActor
struct ArtistNavigationTests {
    @Test
    func `opening the artist on top does not push a second copy`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        let navigator = LibraryNavigator(environment: environment, viewController: root)

        navigator.open(.artist(ArtistReference(name: "周杰伦")), animated: false)
        #expect(navigation.viewControllers.count == 2)
        let page = try #require(navigation.topViewController as? ArtistDetailViewController)

        // The same artist in another spelling is the same page.
        navigator.open(.artist(ArtistReference(name: "周杰倫")), animated: false)
        #expect(navigation.topViewController === page)

        navigator.open(.artist(ArtistReference(name: "Adele")), animated: false)
        #expect(navigation.viewControllers.count == 3)
    }

    @Test
    func `one artist is an action, several a submenu, none nothing`() throws {
        var opened: [String] = []
        let open: (ArtistReference) -> Void = { opened.append($0.name) }

        let single = try #require(ArtistMenuProvider.goToArtist([ArtistReference(name: "Adele")], open: open))
        #expect(single is UIAction)
        #expect((single as? UIAction)?.title == String(localized: "Go to Artist"))

        let several = try #require(ArtistMenuProvider.goToArtist(
            [ArtistReference(name: "周杰伦"), ArtistReference(name: "费玉清")],
            open: open,
        ) as? UIMenu)
        #expect(several.children.compactMap { ($0 as? UIAction)?.title } == ["周杰伦", "费玉清"])

        #expect(ArtistMenuProvider.goToArtist([], open: open) == nil)
        #expect(ArtistMenuProvider.goToArtist([ArtistReference(name: "Various Artists")], open: open) == nil)
        #expect(ArtistMenuProvider.goToArtist([ArtistReference(name: "")], open: open) == nil)
    }

    @Test
    func `the artist whose page this is is left out`() {
        let adele = ArtistReference(name: "Adele")
        #expect(ArtistMenuProvider.goToArtist([adele], excluding: adele.key) { _ in } == nil)
        let entry = ArtistMenuProvider.goToArtist(
            [adele, ArtistReference(name: "Ed Sheeran")],
            excluding: adele.key,
        ) { _ in }
        #expect((entry as? UIAction) != nil, "one artist left: a plain action")
    }

    @Test
    func `credits list main performers first, then others named, then guests`() {
        let credits = [
            ArtistCredit(key: ArtistIdentity.key(for: "Rihanna"), name: "Rihanna", role: .guest, position: 0),
            ArtistCredit(key: ArtistIdentity.key(for: "Nick Cave"), name: "Nick Cave", role: .alsoOn, position: 1),
            ArtistCredit(key: ArtistIdentity.key(for: "Eminem"), name: "Eminem", role: .main, position: 2),
            ArtistCredit(key: ArtistIdentity.key(for: "eminem"), name: "eminem", role: .guest, position: 3),
            ArtistCredit(key: ArtistIdentity.key(for: "Various Artists"), name: "Various Artists", role: .main, position: 4),
        ]
        let artists = LibraryResolver.navigableArtists(credits, serverIDs: [ArtistIdentity.key(for: "Eminem"): "ar-7"])
        #expect(artists.map(\.name) == ["Eminem", "Nick Cave", "Rihanna"])
        #expect(artists.first?.serverID == "ar-7")
    }

    @Test
    func `Artists builds the artist list as its root`() {
        #expect(RootDestination.artists.title == String(localized: "Artists"))
        #expect(RootDestination.artists.imageName == "music.mic")
        let root = RootDestination.artists.makeRootViewController(environment: TestLibrarySandbox().makeEnvironment())
        #expect(root is ArtistsViewController)
    }

    /// The covers start where the rows do: the margins already hold the
    /// safe area, so the shelf must not add it again (iPad sidebar).
    @Test
    func `album shelf starts at the content margins`() throws {
        let cell = AlbumShelfCell(style: .default, reuseIdentifier: AlbumShelfCell.reuseID)
        cell.frame = CGRect(x: 0, y: 0, width: 834, height: 260)
        cell.contentView.preservesSuperviewLayoutMargins = false
        cell.contentView.layoutMargins = UIEdgeInsets(top: 0, left: 204, bottom: 0, right: 30)
        cell.layoutIfNeeded()
        let shelf = try #require(cell.contentView.subviews.compactMap { $0 as? UICollectionView }.first)
        let layout = try #require(shelf.collectionViewLayout as? UICollectionViewFlowLayout)
        #expect(layout.sectionInset.left == 204)
        #expect(layout.sectionInset.right == 30)
        #expect(shelf.contentInsetAdjustmentBehavior == .never)
    }

    @Test
    func `song rows on an artist page leave out only that artist`() {
        let own = LibrarySongRow(makeMockTrack(trackID: "t1", artistName: "林夏", albumTitle: "城市夜行"))
        let other = LibrarySongRow(makeMockTrack(trackID: "t2", artistName: "林夏 & 白鹭", albumTitle: "雨后"))
        let key = ArtistIdentity.key(for: "林夏")
        #expect(SongRowContent(song: own, pageArtistKey: key).subtitle == "城市夜行")
        #expect(SongRowContent(song: other, pageArtistKey: key).subtitle == ["林夏 & 白鹭", "雨后"].joinedForDisplay)
        #expect(SongRowContent(song: own).subtitle == ["林夏", "城市夜行"].joinedForDisplay)
    }

    @Test
    func `artist counts leave out a zero part`() {
        #expect(LibrarySummaryText.artistCounts(albums: 3, songs: 27) == [
            String(localized: "\(3) albums"), String(localized: "\(27) songs"),
        ].joinedForDisplay)
        #expect(LibrarySummaryText.artistCounts(albums: 0, songs: 1) == String(localized: "1 song"))
        #expect(LibrarySummaryText.artistCounts(albums: 1, songs: 0) == String(localized: "1 album"))
        #expect(LibrarySummaryText.artistCounts(albums: 0, songs: 0).isEmpty)
    }

    private static func subtitleButton(in view: UIView) -> UIButton? {
        for subview in view.subviews {
            if let button = subview as? UIButton, button.accessibilityIdentifier == "header.subtitle" {
                return button
            }
            if let found = subtitleButton(in: subview) {
                return found
            }
        }
        return nil
    }

    @Test
    func `the header artist is a button: one opens at a tap, several open a menu`() throws {
        let cell = MediaHeaderCell(style: .default, reuseIdentifier: nil)
        var opened: [String] = []
        cell.onSubtitleLink = { opened.append($0) }
        var content = MediaHeaderContent(
            title: "25",
            subtitle: "Adele",
            subtitleLinks: [MediaHeaderLink(id: "adele", title: "Adele")],
            detail: "",
            artworkURL: nil,
            placeholderSymbol: "square.stack.fill",
            buttons: [],
        )
        cell.configure(content)
        let button = try #require(Self.subtitleButton(in: cell.contentView))
        #expect(button.isHidden == false)
        #expect(button.configuration?.title == "Adele")
        #expect(button.showsMenuAsPrimaryAction == false)
        button.sendActions(for: .primaryActionTriggered)
        #expect(opened == ["adele"])

        content.subtitle = "周杰伦 & 费玉清"
        content.subtitleLinks = [MediaHeaderLink(id: "a", title: "周杰伦"), MediaHeaderLink(id: "b", title: "费玉清")]
        cell.configure(content)
        #expect(button.showsMenuAsPrimaryAction)
        let entries = button.menu?.children.compactMap { $0 as? UIMenu }.first?.children ?? []
        #expect(entries.compactMap { ($0 as? UIAction)?.title } == ["周杰伦", "费玉清"])

        content.subtitleLinks = []
        cell.configure(content)
        #expect(button.isHidden)
    }

    /// Nothing but the opener's hint and no server: the link needs neither
    /// the network nor the library.
    @Test
    func `tapping the artist in the album header opens the artist page with no server`() async throws {
        let environment = TestLibrarySandbox().makeEnvironment()
        let album = CatalogAlbum(
            id: "al-header",
            type: "albums",
            href: nil,
            attributes: CatalogAlbumAttributes(artistName: "Adele", name: "25"),
            relationships: nil,
        )
        let page = AlbumDetailViewController(reference: AlbumReference(album: album), environment: environment)
        let navigation = UINavigationController(rootViewController: page)
        try await withWindow(showing: navigation) { _ in
            await waitUntil("the header shows the artist as a link") {
                Self.subtitleButton(in: page.tableView)?.isHidden == false
            }
            Self.subtitleButton(in: page.tableView)?.sendActions(for: .primaryActionTriggered)
            let artistPage = navigation.topViewController as? ArtistDetailViewController
            #expect(artistPage?.reference.key == ArtistIdentity.key(for: "Adele"))
        }
    }

    @Test
    func `a round header image stays round at accessibility sizes`() {
        let cell = MediaHeaderCell(style: .default, reuseIdentifier: nil)
        cell.configure(MediaHeaderContent(
            title: "Adele",
            subtitle: "",
            detail: "",
            artworkURL: nil,
            placeholderSymbol: "music.mic",
            isArtworkCircular: true,
            buttons: [],
        ))
        #expect(cell.artworkImageView.layer.cornerRadius == 110)

        guard #available(iOS 17.0, *) else { return }
        cell.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        cell.updateTraitsIfNeeded()
        #expect(cell.artworkImageView.layer.cornerRadius == 80)
    }
}
