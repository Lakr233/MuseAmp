@testable import MuseAmp
import MuseAmpDatabaseKit
import SubsonicClientKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct SearchViewControllerTests {
    // MARK: - Field

    @Test
    func `Search keeps its field stacked under the title`() throws {
        let sandbox = TestLibrarySandbox()
        let controller = SearchViewController(environment: sandbox.makeEnvironment())
        controller.loadViewIfNeeded()

        #expect(controller.definesPresentationContext)
        #expect(!controller.navigationItem.hidesSearchBarWhenScrolling)
        #expect(controller.navigationItem.preferredSearchBarPlacement == .stacked)

        let searchController = try #require(controller.navigationItem.searchController)
        #expect(!searchController.obscuresBackgroundDuringPresentation)
        #expect(searchController.searchBar.placeholder != nil)
        #expect(searchController.searchBar.accessibilityIdentifier == "search.bar")
        #expect(controller.resultsTableView.accessibilityIdentifier == "search.results")
        #expect(controller.historyTableView.accessibilityIdentifier == "search.history")
    }

    // MARK: - States

    @Test
    func `Before a search the history shows, or a hint; results replace it and bring the scopes`() async throws {
        try await withSearchScreen { controller, _ in
            controller.render(SearchViewState())
            #expect(controller.content == .message(.hint))
            #expect(controller.scopeBar.alpha == 0)

            controller.render(SearchViewState(history: ["Lantern", "Harbor"]))
            #expect(controller.content == .history)
            #expect(!controller.historyTableView.isHidden)
            #expect(controller.historyDataSource.snapshot().itemIdentifiers == ["Lantern", "Harbor"])

            controller.render(makeState([songSection()]))
            #expect(controller.content == .results)
            #expect(controller.historyTableView.isHidden)
            #expect(controller.scopeBar.alpha == 1)
        }
    }

    @Test
    func `The old rows stay until a new query has its first answer`() async throws {
        try await withSearchScreen { controller, _ in
            controller.render(makeState([songSection()]))
            var waiting = makeState([], query: "lanterns")
            waiting.hasAnswer = false
            controller.render(waiting)
            #expect(controller.content == .results)

            controller.render(makeState([], query: "lanterns"))
            #expect(controller.content == .message(.noResults(.none)))
        }
    }

    @Test
    func `Nothing found and the server pending is not an empty result`() async throws {
        try await withSearchScreen { controller, _ in
            controller.render(makeState([], activity: .searchingServer))
            #expect(controller.content == .message(.pending(.searchingServer)))

            controller.render(makeState([], activity: .serverFailed))
            #expect(controller.content == .message(.noResults(.serverFailed)))
        }
    }

    @Test(arguments: [SearchActivity.preparingLyrics, .searchingServer, .serverFailed, .offline])
    func `What is missing is said in one row after the results`(activity: SearchActivity) async throws {
        try await withSearchScreen { controller, _ in
            controller.render(makeState([songSection()], activity: activity))
            let snapshot = controller.resultsDataSource.snapshot()
            #expect(snapshot.sectionIdentifiers == [.results(.songs), .status])

            let cell = try #require(controller.resultsTableView.cellForRow(at: IndexPath(row: 0, section: 1)))
            #expect(cell.accessibilityIdentifier == "search.status")

            controller.render(makeState([songSection()]))
            #expect(controller.resultsDataSource.snapshot().sectionIdentifiers == [.results(.songs)])
        }
    }

    @Test
    func `A scope shows only its own kinds, without a header`() async throws {
        try await withSearchScreen { controller, _ in
            controller.render(makeState([lyricsSection(), songSection()]))
            controller.resultsTableView.layoutIfNeeded()
            #expect(controller.resultsTableView.headerView(forSection: 0) != nil)

            var state = makeState([lyricsSection(), songSection()])
            state.scope = .lyrics
            controller.render(state)
            controller.resultsTableView.layoutIfNeeded()
            #expect(controller.resultsDataSource.snapshot().sectionIdentifiers == [.results(.lyrics)])
            #expect(controller.scopeBar.selectedScope == .lyrics)
            #expect(controller.resultsTableView.headerView(forSection: 0) == nil)
        }
    }

    @Test
    func `The scopes are in the designed order, Artists after Albums`() async throws {
        #expect(SearchScope.allCases == [.all, .songs, .albums, .artists, .playlists, .lyrics])
        let artists = SearchResultSection(kind: .artists, rows: [artistRow()], canShowAll: false)
        try await withSearchScreen { controller, _ in
            controller.render(makeState([artists, songSection()]))
            let sections = controller.resultsDataSource.snapshot().sectionIdentifiers
            #expect(sections.first == .results(.artists))
        }
    }

    @Test
    func `An identifier that appears twice is shown once`() async throws {
        try await withSearchScreen { controller, _ in
            let section = songSection()
            controller.render(makeState([
                SearchResultSection(kind: .songs, rows: section.rows + section.rows, canShowAll: false),
            ]))
            #expect(controller.resultsDataSource.snapshot().numberOfItems(inSection: .results(.songs)) == 1)
        }
    }

    // MARK: - Rows

    @Test
    func `Every row has a label, an identifier and a menu`() async throws {
        try await withSearchScreen { controller, environment in
            let playlist = environment.playlistStore.createPlaylist(name: "Lantern Walk")
            let sections = [
                songSection(),
                SearchResultSection(kind: .albums, rows: [albumRow()], canShowAll: false),
                SearchResultSection(kind: .playlists, rows: [
                    .playlist(PlaylistSearchHit(
                        playlistID: playlist.id,
                        name: HighlightedText(text: playlist.name),
                        trackCount: 0,
                        matchedSong: nil,
                    )),
                ], canShowAll: false),
                lyricsSection(),
                SearchResultSection(kind: .serverSongs, rows: [serverSongRow()], canShowAll: false),
                SearchResultSection(kind: .serverAlbums, rows: [serverAlbumRow()], canShowAll: false),
                SearchResultSection(kind: .artists, rows: [artistRow()], canShowAll: false),
                SearchResultSection(kind: .serverArtists, rows: [serverArtistRow()], canShowAll: false),
            ]
            controller.render(makeState(sections))
            controller.resultsTableView.layoutIfNeeded()

            for (sectionIndex, section) in sections.enumerated() {
                for (rowIndex, row) in section.rows.enumerated() {
                    let indexPath = IndexPath(row: rowIndex, section: sectionIndex)
                    controller.resultsTableView.scrollToRow(at: indexPath, at: .middle, animated: false)
                    controller.resultsTableView.layoutIfNeeded()
                    let cell = try #require(controller.resultsTableView.cellForRow(at: indexPath))
                    #expect(cell.accessibilityLabel?.isEmpty == false)
                    #expect(cell.accessibilityIdentifier == "search.result.\(section.kind.rawValue).\(rowIndex)")
                    if case .moreLyrics = row {
                        continue
                    }
                    let menu = try #require(controller.contextMenu(for: row))
                    #expect(!menu.children.isEmpty)
                }
            }
        }
    }

    @Test
    func `Every album, song and lyrics result opens its album page`() async throws {
        try await withSearchScreen { controller, _ in
            let navigationController = try #require(controller.navigationController)
            // Pages are pushed with an animation; each check waits for it
            // to end, so the next pop and push are not swallowed.
            func opened(_ open: () -> Void) async throws -> AlbumDetailViewController {
                navigationController.popToRootViewController(animated: false)
                await waitUntil { navigationController.topViewController === controller }
                open()
                await waitUntil {
                    navigationController.topViewController is AlbumDetailViewController
                        && navigationController.transitionCoordinator == nil
                }
                return try #require(navigationController.topViewController as? AlbumDetailViewController)
            }

            let localAlbum = try await opened { controller.open(albumRow()) }
            #expect(localAlbum.reference.albumID == "album-1")

            let serverAlbum = try await opened { controller.open(serverAlbumRow()) }
            #expect(serverAlbum.reference.albumID == "server-album")

            let serverSong = try await opened { controller.open(serverSongRow(albumID: "server-album")) }
            #expect(serverSong.reference.albumID == "server-album")
            #expect(serverSong.reference.highlightSongIDs == ["server-song"])

            // Songs and lyrics play when tapped; Go to Album opens them.
            // No embedded cover, so the page loads no artwork file the
            // sandbox does not have.
            let track = AudioTrackRecord(
                trackID: "song-3",
                albumID: "album-3",
                fileExtension: "m4a",
                relativePath: "album-3/song-3.m4a",
                fileSizeBytes: 1024,
                fileModifiedAt: Date(timeIntervalSince1970: 1_700_000_000),
                durationSeconds: 200,
                title: "Harbor",
                artistName: "Artist",
                albumTitle: "Album",
            )
            let passage = LyricsPassage(index: 0, lines: [
                LyricsSnippetLine(text: HighlightedText(text: "carry your lantern"), time: 84, isMatch: true),
            ])
            let line = LyricLineRef(song: SongRef(track), time: passage.startTime, text: passage.copyText)
            let goToAlbum = try #require(
                controller.menus.accessibilityActions(.lyricLine(line))
                    .first { $0.name == String(localized: "Go to Album") },
            )
            let lyrics = try await opened { _ = goToAlbum.actionHandler?(goToAlbum) }
            #expect(lyrics.reference.songID == "song-3")
            #expect(lyrics.reference.albumID == "album-3")
        }
    }

    @Test
    func `Library and server artist results open the artist page`() async throws {
        try await withSearchScreen { controller, _ in
            let navigationController = try #require(controller.navigationController)
            func opened(_ open: () -> Void) async throws -> ArtistDetailViewController {
                navigationController.popToRootViewController(animated: false)
                await waitUntil { navigationController.topViewController === controller }
                open()
                await waitUntil {
                    navigationController.topViewController is ArtistDetailViewController
                        && navigationController.transitionCoordinator == nil
                }
                return try #require(navigationController.topViewController as? ArtistDetailViewController)
            }

            let library = try await opened { controller.open(artistRow()) }
            #expect(library.reference == ArtistReference(key: "artist", name: "Artist", serverID: nil))

            let server = try await opened { controller.open(serverArtistRow()) }
            #expect(server.reference.serverID == "server-artist")
            #expect(server.reference.key == ArtistIdentity.key(for: "Lantern Choir"))
        }
    }

    @Test
    func `Song, album, server song and server album menus offer Go to Artist`() async throws {
        try await withSearchScreen { controller, _ in
            // Go to Artist reads the credits when the menu opens, so it is a
            // deferred element beside Go to Album or Open.
            func sectionHoldsDeferredElement(beside title: String, in menu: UIMenu) -> Bool {
                for case let section as UIMenu in menu.children {
                    let titles = section.children.compactMap { ($0 as? UIAction)?.title }
                    if titles.contains(title) {
                        return section.children.contains { $0 is UIDeferredMenuElement }
                    }
                    if sectionHoldsDeferredElement(beside: title, in: section) {
                        return true
                    }
                }
                return false
            }
            let cases: [(SearchRow, String)] = [
                (songSection().rows[0], String(localized: "Go to Album")),
                (serverSongRow(), String(localized: "Go to Album")),
            ]
            for (row, anchor) in cases {
                let menu = try #require(controller.contextMenu(for: row))
                #expect(sectionHoldsDeferredElement(beside: anchor, in: menu), "\(row.id)")
            }
            // An album's Go to Artist is a section of its own, and no row
            // opens its album from the menu: a tap does (plan §4.5).
            for row in [serverAlbumRow(), albumRow()] {
                let menu = try #require(controller.contextMenu(for: row))
                let sections = menu.children.compactMap { $0 as? UIMenu }
                #expect(sections.contains { $0.children.count == 1 && $0.children.first is UIDeferredMenuElement }, "\(row.id)")
                let titles = sections.flatMap(\.children).compactMap { ($0 as? UIAction)?.title }
                #expect(!titles.contains("Open Album"), "\(row.id)")
                #expect(titles.contains(String(localized: "Save as Playlist")), "\(row.id)")
            }
        }
    }

    @Test
    func `The results and recent searches end clear of the bottom edge effect`() async throws {
        guard #available(iOS 26.0, *) else { return }
        try await withSearchScreen { controller, _ in
            for bottomBarHeight: CGFloat in [0, 80] {
                controller.additionalSafeAreaInsets.bottom = bottomBarHeight
                controller.view.window?.layoutIfNeeded()
                let safeAreaBottom = controller.view.safeAreaInsets.bottom
                for tableView in [controller.resultsTableView, controller.historyTableView] {
                    #expect(tableView.adjustedContentInset.bottom == safeAreaBottom + 40)
                }
            }
        }
    }

    @Test
    func `Artist rows can be shown as soon as their scope is`() throws {
        let sandbox = TestLibrarySandbox()
        let controller = SearchViewController(environment: sandbox.makeEnvironment())
        controller.loadViewIfNeeded()
        let menu = try #require(controller.contextMenu(for: artistRow()))
        #expect(!menu.children.isEmpty)
    }

    @Test
    func `A match in the details is highlighted behind the first part`() {
        let joined = HighlightedText.joinedForDisplay([
            HighlightedText(text: "五月天", ranges: [NSRange(location: 0, length: 1)]),
            HighlightedText(text: "Lantern", ranges: [NSRange(location: 0, length: 4)]),
        ])
        let details = joined.text as NSString
        let highlighted = joined.ranges.map { range in details.substring(with: range) }
        #expect(highlighted == ["五", "Lant"])
    }

    @Test
    func `A range outside the text is ignored`() {
        let text = NSAttributedString(
            highlighted: HighlightedText(text: "Lantern", ranges: [NSRange(location: 4, length: 40)]),
            font: .rowTitle,
            color: .label,
        )
        #expect(text.string == "Lantern")
    }

    /// Albums known only from stored song rows have no artist or song
    /// count, so their row is a title alone.
    @Test(arguments: [false, true])
    func `A row without details centres its title on the artwork`(hasDetails: Bool) throws {
        let cell = SearchMediaCell(style: .default, reuseIdentifier: nil)
        let details = hasDetails ? "陳靜, 3 songs" : ""
        cell.configure(
            content: MediaRowContent(title: "燈火 Remote Only", placeholderIcon: "square.stack.fill"),
            title: HighlightedText(text: "燈火 Remote Only"),
            subtitle: HighlightedText(text: details),
            artworkURL: nil,
        )
        cell.frame = CGRect(x: 0, y: 0, width: 402, height: 60)
        cell.layoutIfNeeded()

        let artwork = try #require(Self.descendants(of: cell.contentView).first { $0 is MuseAmpImageView })
        let title = try #require(Self.descendants(of: cell.contentView)
            .compactMap { $0 as? UILabel }
            .first { $0.attributedText?.string == "燈火 Remote Only" })
        let artworkFrame = artwork.convert(artwork.bounds, to: cell.contentView)
        let titleFrame = title.convert(title.bounds, to: cell.contentView)
        if hasDetails {
            #expect(abs(titleFrame.minY - artworkFrame.minY) < 1)
        } else {
            #expect(abs(titleFrame.midY - artworkFrame.midY) < 1)
        }
    }

    private static func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    @Test
    func `A long lyric line loses its front, not its match`() {
        let width: CGFloat = 260
        let front = String(repeating: "some words before ", count: 12)
        let line = HighlightedText(
            text: front + "the lantern",
            ranges: [NSRange(location: front.utf16.count + 4, length: 7)],
        )
        let shortened = SearchLyricsLayout.keepingMatchVisible(line, font: .rowSubtitle, width: width, lineLimit: 1)
        #expect(shortened.text.hasPrefix("…"))
        #expect(shortened.text.count < line.text.count)
        let match = shortened.ranges[0]
        #expect((shortened.text as NSString).substring(with: match) == "lantern")
        let lead = (shortened.text as NSString).substring(to: match.location) as NSString
        #expect(lead.size(withAttributes: [.font: UIFont.rowSubtitle]).width < width / 2)

        // Two lines, at the accessibility sizes, keep more of the front.
        let twoLines = SearchLyricsLayout.keepingMatchVisible(line, font: .rowSubtitle, width: width, lineLimit: 2)
        #expect(twoLines.text.count > shortened.text.count)
        #expect((twoLines.text as NSString).substring(with: twoLines.ranges[0]) == "lantern")

        let short = HighlightedText(text: "the lantern", ranges: [NSRange(location: 4, length: 7)])
        #expect(SearchLyricsLayout.keepingMatchVisible(short, font: .rowSubtitle, width: width, lineLimit: 1) == short)
    }

    @Test
    func `A lyrics result reads its title and the matched line, not the line after it`() async throws {
        try await withSearchScreen { controller, _ in
            controller.render(makeState([lyricsSection()]))
            controller.resultsTableView.layoutIfNeeded()
            let cell = try #require(controller.resultsTableView.cellForRow(at: IndexPath(row: 0, section: 0)))
            let label = try #require(cell.accessibilityLabel)
            #expect(label.contains("Harbor"))
            #expect(label.contains("carry your lantern"))
            #expect(!label.contains("down to the harbor"))
        }
    }

    // MARK: - Focus

    /// UIKit focuses the field once more at the end of the presentation.
    @Test
    func `A row chosen while the field opens keeps the keyboard away`() async throws {
        try await withSearchScreen { controller, _ in
            let searchBar = controller.searchController.searchBar
            #expect(controller.searchBarShouldBeginEditing(searchBar))

            controller.willPresentSearchController(controller.searchController)
            controller.dismissKeyboard()
            controller.didPresentSearchController(controller.searchController)
            #expect(!controller.searchBarShouldBeginEditing(searchBar))

            await waitUntil { controller.searchBarShouldBeginEditing(searchBar) }
            #expect(controller.searchBarShouldBeginEditing(searchBar))
        }
    }

    // MARK: - Layout changes

    // The tests run on Mac, where a layout pass returns to the sidebar, so
    // the layouts are switched by hand.

    @Test
    func `A fold keeps the query and the scope`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let root = MainController(environment: environment)
        try await withHostWindow(showing: root, size: CGSize(width: 1024, height: 768)) {
            root.transitionToMode(.compact)
            root.openSearchFromKeyboard()
            environment.searchSession.updateText("lantern", isComposing: false)
            environment.searchSession.selectScope(.lyrics)

            root.transitionToMode(.relaxed)
            #expect(root.selectedDestination == .search)
            let controller = try #require(
                root.activeContentNavigationController?.viewControllers.first as? SearchViewController,
            )
            await waitUntil { controller.presented.query != nil }
            #expect(controller.searchController.searchBar.text == "lantern")
            #expect(controller.presented.query?.text == "lantern")
            #expect(controller.scopeBar.selectedScope == .lyrics)

            root.transitionToMode(.compact)
            #expect(environment.searchSession.state.text == "lantern")
            #expect(environment.searchSession.state.scope == .lyrics)
        }
        environment.searchSession.clear()
    }

    @Test
    func `A fold keeps the row at the top of the list`() async throws {
        let rows = (0 ..< 60).map { index in songRow(id: "song-\(index)", title: "Lantern \(index)") }
        let sections = [SearchResultSection(kind: .songs, rows: rows, canShowAll: false)]
        try await withSearchScreen { controller, environment in
            controller.render(makeState(sections))
            controller.view.layoutIfNeeded()
            environment.searchSession.scrollAnchor = .song("song-30")

            controller.suppressAutomaticFocusForLayoutSwap()
            controller.view.layoutIfNeeded()
            let visible = controller.resultsTableView.indexPathsForVisibleRows ?? []
            #expect(visible.contains(IndexPath(row: 30, section: 0)))

            controller.recordScrollAnchor()
            #expect(environment.searchSession.scrollAnchor == .song("song-30"))
        }
    }

    @Test
    func `Command-F opens Search in both layouts`() async throws {
        let sandbox = TestLibrarySandbox()
        let root = MainController(environment: sandbox.makeEnvironment())
        try await withHostWindow(showing: root, size: CGSize(width: 1024, height: 768)) {
            let command = try #require(root.keyCommands?.first { $0.input == "f" && $0.modifierFlags == .command })
            #expect(command.wantsPriorityOverSystemBehavior)

            root.transitionToMode(.compact)
            root.perform(command.action)
            #expect(root.compactTabBarController.selectedRootDestination == .search)

            root.compactTabBarController.selectRootDestination(.albums)
            root.transitionToMode(.relaxed)
            #expect(root.selectedDestination == .albums)
            root.perform(command.action)
            #expect(root.selectedDestination == .search)
        }
    }
}

// MARK: - Fixtures

private extension SearchViewControllerTests {
    func withSearchScreen(
        _ body: (SearchViewController, AppEnvironment) async throws -> Void,
    ) async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controller = SearchViewController(environment: environment)
        try await withHostWindow(showing: UINavigationController(rootViewController: controller)) {
            try await body(controller, environment)
        }
        withExtendedLifetime(sandbox) {}
    }

    func waitUntil(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(30)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func withHostWindow(
        showing controller: UIViewController,
        size: CGSize = CGSize(width: 400, height: 800),
        _ body: () async throws -> Void,
    ) async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        try await body()
    }

    func makeState(
        _ sections: [SearchResultSection],
        query: String = "lantern",
        activity: SearchActivity = .none,
    ) -> SearchViewState {
        SearchViewState(
            text: query,
            query: SearchQuery(query),
            sections: sections,
            activity: activity,
            hasAnswer: true,
        )
    }

    func songRow(id: String = "song-1", title: String = "Lantern") -> SearchRow {
        .song(SongSearchHit(
            track: makeMockTrack(trackID: id, title: title),
            title: HighlightedText(text: title, ranges: [NSRange(location: 0, length: 7)]),
            artist: HighlightedText(text: "Artist"),
            album: HighlightedText(text: "Album"),
        ))
    }

    func songSection() -> SearchResultSection {
        SearchResultSection(kind: .songs, rows: [songRow()], canShowAll: true)
    }

    func albumRow() -> SearchRow {
        .album(AlbumSearchHit(
            album: AlbumGroup(albumID: "album-1", albumTitle: "Album", artistName: "Artist", trackCount: 1, totalDurationSeconds: 60),
            title: HighlightedText(text: "Album"),
            artist: HighlightedText(text: "Artist"),
        ))
    }

    func artistRow() -> SearchRow {
        .artist(ArtistSearchHit(
            artist: ArtistReference(key: "artist", name: "Artist", serverID: nil),
            name: HighlightedText(text: "Artist"),
            albumCount: 1,
            songCount: 2,
            artworkTrackID: nil,
        ))
    }

    func serverArtistRow() -> SearchRow {
        .serverArtist(ServerArtistHit(
            artist: ArtistReference(name: "Lantern Choir", serverID: "server-artist"),
            name: HighlightedText(text: "Lantern Choir"),
            artwork: nil,
            albumCount: 3,
        ))
    }

    func lyricsSection() -> SearchResultSection {
        let track = makeMockTrack(trackID: "song-2", title: "Harbor")
        func passage(_ index: Int) -> LyricsPassage {
            LyricsPassage(index: index, lines: [
                LyricsSnippetLine(
                    text: HighlightedText(text: "carry your lantern", ranges: [NSRange(location: 11, length: 7)]),
                    time: 84,
                    isMatch: true,
                ),
                LyricsSnippetLine(text: HighlightedText(text: "down to the harbor"), time: 88, isMatch: false),
            ])
        }
        return SearchResultSection(kind: .lyrics, rows: [
            .lyrics(LyricsSearchHit(
                track: track,
                title: HighlightedText(text: "Harbor"),
                artist: HighlightedText(text: "Artist"),
                best: passage(0),
                others: [passage(1), passage(2)],
            )),
            .lyricsPassage(track: track, passage: passage(1)),
            .moreLyrics(trackID: track.trackID, count: 1),
        ], canShowAll: false)
    }

    func serverSongRow(albumID: String? = nil) -> SearchRow {
        .serverSong(ServerSongHit(
            song: CatalogSong(
                id: "server-song",
                type: "songs",
                href: nil,
                attributes: CatalogSongAttributes(name: "Lantern", artistName: "Artist"),
                relationships: albumID.map { albumID in
                    CatalogSongRelationships(albums: ResourceList(
                        href: nil,
                        next: nil,
                        data: [CatalogAlbum(
                            id: albumID,
                            type: "albums",
                            href: nil,
                            attributes: CatalogAlbumAttributes(artistName: "Artist", name: "Lantern"),
                            relationships: nil,
                        )],
                    ))
                },
            ),
            title: HighlightedText(text: "Lantern"),
            artist: HighlightedText(text: "Artist"),
            album: HighlightedText(text: ""),
        ))
    }

    func serverAlbumRow() -> SearchRow {
        .serverAlbum(ServerAlbumHit(
            album: CatalogAlbum(
                id: "server-album",
                type: "albums",
                href: nil,
                attributes: CatalogAlbumAttributes(artistName: "Artist", name: "Lantern"),
                relationships: nil,
            ),
            title: HighlightedText(text: "Lantern"),
            artist: HighlightedText(text: "Artist"),
        ))
    }
}
