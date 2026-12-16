import AVFoundation
import CoreMedia
import Foundation
import LNPopupController
@testable import MuseAmp
import MuseAmpDatabaseKit
@testable import MuseAmpPlayerKit
import ObjectiveC
import SubsonicClientKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct RepoInvariantsTests {
    // MARK: - Album Detail Menu

    @Test
    func `DownloadMenuProvider switches between enabled Download All Songs and disabled All Downloaded`() {
        let downloadAll = DownloadMenuProvider.downloadAllAction(allDownloaded: false) {}
        #expect(downloadAll.title == String(localized: "Download All Songs"))
        #expect(!downloadAll.attributes.contains(.disabled))

        let allDownloaded = DownloadMenuProvider.downloadAllAction(allDownloaded: true) {}
        #expect(allDownloaded.title == String(localized: "All Downloaded"))
        #expect(allDownloaded.attributes.contains(.disabled))
    }

    @Test
    func `AlbumDetailViewController download action reflects whether every track is downloaded`() async throws {
        try await withAsyncEnvironment { sandbox, environment in
            let firstSong = makeCatalogSong(id: "track-1", name: "Track 1")
            let secondSong = makeCatalogSong(id: "track-2", name: "Track 2")
            let controller = makeAlbumDetailController(
                environment: environment,
                tracks: [firstSong, secondSong],
            )

            let initialAction = controller.makeDownloadAllAction()
            #expect(initialAction.title == String(localized: "Download All Songs"))
            #expect(!initialAction.attributes.contains(.disabled))

            _ = try await sandbox.ingestTrack(
                makeMockTrack(
                    trackID: firstSong.id,
                    relativePath: "Artist/Album/Track 1.m4a",
                    title: firstSong.attributes.name,
                ),
                into: environment.libraryDatabase,
            )

            let partialAction = controller.makeDownloadAllAction()
            #expect(partialAction.title == String(localized: "Download All Songs"))
            #expect(!partialAction.attributes.contains(.disabled))

            _ = try await sandbox.ingestTrack(
                makeMockTrack(
                    trackID: secondSong.id,
                    relativePath: "Artist/Album/Track 2.m4a",
                    title: secondSong.attributes.name,
                ),
                into: environment.libraryDatabase,
            )

            let completeAction = controller.makeDownloadAllAction()
            #expect(completeAction.title == String(localized: "All Downloaded"))
            #expect(completeAction.attributes.contains(.disabled))

            let menuDownloadAction = try #require(
                findAction(titled: String(localized: "All Downloaded"), in: controller.buildAddMenu()),
            )
            #expect(menuDownloadAction.attributes.contains(.disabled))
        }
    }

    @Test
    func `AlbumDetailViewController finds the downloaded songs of a partly downloaded album in album order`() async throws {
        try await withAsyncEnvironment { sandbox, environment in
            let songs = (1 ... 3).map { makeCatalogSong(id: "track-\($0)", name: "Track \($0)") }
            let controller = makeAlbumDetailController(environment: environment, tracks: songs)
            #expect(controller.downloadedAlbumPlaybackTracks().isEmpty)

            for song in [songs[2], songs[1]] {
                _ = try await sandbox.ingestTrack(
                    makeMockTrack(
                        trackID: song.id,
                        relativePath: "Artist/Album/\(song.attributes.name).m4a",
                        title: song.attributes.name,
                    ),
                    into: environment.libraryDatabase,
                )
            }

            // One query (downloadedTrackIDs(among:)), album order kept.
            #expect(controller.downloadedAlbumPlaybackTracks().map(\.id) == ["track-2", "track-3"])
        }
    }

    @Test
    func `CopyMenuProvider album menu exposes album, artist, and all song names`() {
        let menu = CopyMenuProvider.albumMenu(
            albumName: "Album",
            artistName: "Artist",
            songNames: ["Track 1", "Track 2"],
        )
        let actions = menu.children.compactMap { $0 as? UIAction }

        #expect(menu.title == String(localized: "Copy"))
        #expect(actions.map(\.title) == [
            String(localized: "Copy Album Name"),
            String(localized: "Copy Artist Name"),
            String(localized: "Copy All Song Names"),
        ])
        #expect(actions.allSatisfy { !$0.attributes.contains(.disabled) })
    }

    @Test
    func `AlbumDetailViewController Save to Playlist is nil when empty and forbids creating playlists`() throws {
        try withEnvironment { _, environment in
            let controller = makeAlbumDetailController(
                environment: environment,
                tracks: [makeCatalogSong(id: "track-1", name: "Track 1")],
            )

            // PlaylistStore seeds Liked Songs on initialization; clear it to exercise the empty branch.
            environment.playlistStore.deletePlaylists(
                ids: environment.playlistStore.playlists.map(\.id),
            )
            try #require(environment.playlistStore.playlists.isEmpty)

            #expect(controller.makeSaveToPlaylistMenu() == nil)
            let emptyMenuElementTitles = controller.buildAddMenu().children
                .compactMap { $0 as? UIMenu }
                .flatMap(\.children)
                .map(\.title)
            #expect(!emptyMenuElementTitles.contains(String(localized: "Save to Playlist")))

            let playlist = environment.playlistStore.createPlaylist(name: "Road Trip")
            let captured = try captureUncachedDeferredMenuElements {
                controller.makeSaveToPlaylistMenu()
            }
            let menu = try #require(captured.result)
            let actionTitles = collectActionTitles(in: captured.elements)

            #expect(menu.title == String(localized: "Save to Playlist"))
            #expect(menu.children.count == 1)
            #expect(menu.children.first is UIDeferredMenuElement)
            #expect(captured.providerCount == 1)
            #expect(actionTitles.contains(playlist.name))
            #expect(Set(actionTitles) == Set(environment.playlistStore.playlists.map(\.name)))
            #expect(!actionTitles.contains(String(localized: "New Playlist…")))
            #expect(!actionTitles.contains(String(localized: "New Playlist")))

            let control = try captureUncachedDeferredMenuElements {
                controller.menus.playlist.menu(
                    songsProvider: { [] },
                    allowsCreatingPlaylist: true,
                )
            }
            let controlTitles = collectActionTitles(in: control.elements)
            #expect(control.providerCount == 1)
            #expect(controlTitles.contains(playlist.name))
            #expect(controlTitles.contains(String(localized: "New Playlist…")))
        }
    }

    @Test
    func `AlbumDetailViewController menu orders download before playlist before copy`() throws {
        try withEnvironment { _, environment in
            let controller = makeAlbumDetailController(
                environment: environment,
                tracks: [makeCatalogSong(id: "track-1", name: "Track 1")],
            )
            _ = environment.playlistStore.createPlaylist(name: "Favorites")

            let sections = controller.buildAddMenu().children.compactMap { $0 as? UIMenu }
            try #require(!sections.isEmpty)
            #expect(sections.allSatisfy { $0.options.contains(.displayInline) })

            let downloadTitle = String(localized: "Download All Songs")
            let allDownloadedTitle = String(localized: "All Downloaded")
            let saveAsTitle = String(localized: "Save as Playlist")
            let saveToTitle = String(localized: "Save to Playlist")
            let copyTitle = String(localized: "Copy")

            let downloadIndex = try #require(sections.firstIndex { section in
                section.children.contains { $0.title == downloadTitle || $0.title == allDownloadedTitle }
            })
            let playlistIndex = try #require(sections.firstIndex { section in
                section.children.contains { $0.title == saveAsTitle }
            })
            let saveToIndex = try #require(sections.firstIndex { section in
                section.children.contains { $0.title == saveToTitle }
            })
            let copyIndex = try #require(sections.firstIndex { section in
                section.children.contains { ($0 as? UIMenu)?.title == copyTitle }
            })

            #expect(playlistIndex == saveToIndex)
            #expect(downloadIndex < playlistIndex)
            #expect(playlistIndex < copyIndex)
            #expect(copyIndex == sections.count - 1)

            let copySubmenu = try #require(
                sections[copyIndex].children.compactMap { $0 as? UIMenu }.first { $0.title == copyTitle },
            )
            #expect(copySubmenu.children.compactMap { $0 as? UIAction }.map(\.title) == [
                String(localized: "Copy Album Name"),
                String(localized: "Copy Artist Name"),
                String(localized: "Copy All Song Names"),
            ])

            environment.playlistStore.deletePlaylists(
                ids: environment.playlistStore.playlists.map(\.id),
            )
            try #require(environment.playlistStore.playlists.isEmpty)

            let emptyPlaylistSections = controller.buildAddMenu().children.compactMap { $0 as? UIMenu }
            let emptyDownloadIndex = try #require(emptyPlaylistSections.firstIndex { section in
                section.children.contains { $0.title == downloadTitle || $0.title == allDownloadedTitle }
            })
            let emptyPlaylistIndex = try #require(emptyPlaylistSections.firstIndex { section in
                section.children.contains { $0.title == saveAsTitle }
            })
            let emptyCopyIndex = try #require(emptyPlaylistSections.firstIndex { section in
                section.children.contains { ($0 as? UIMenu)?.title == copyTitle }
            })
            #expect(emptyDownloadIndex < emptyPlaylistIndex)
            #expect(emptyPlaylistIndex < emptyCopyIndex)
            #expect(!emptyPlaylistSections[emptyPlaylistIndex].children.contains { $0.title == saveToTitle })
        }
    }

    @Test
    func `AlbumDetailViewController Save as Playlist is disabled only when tracks are empty`() throws {
        try withEnvironment { _, environment in
            let title = String(localized: "Save as Playlist")
            let controller = makeAlbumDetailController(environment: environment, tracks: [])

            let disabledAction = controller.makeSaveAsPlaylistAction()
            #expect(disabledAction.title == title)
            #expect(disabledAction.attributes.contains(.disabled))
            let menuDisabledAction = try #require(findAction(titled: title, in: controller.buildAddMenu()))
            #expect(menuDisabledAction.attributes.contains(.disabled))

            controller.tracks = [makeCatalogSong(id: "track-1", name: "Track 1")]

            let enabledAction = controller.makeSaveAsPlaylistAction()
            #expect(enabledAction.title == title)
            #expect(!enabledAction.attributes.contains(.disabled))
            let menuEnabledAction = try #require(findAction(titled: title, in: controller.buildAddMenu()))
            #expect(!menuEnabledAction.attributes.contains(.disabled))
        }
    }

    // MARK: - Song Tap Contract

    @Test
    func `Tapping a track while idle plays it immediately with the provided queue`() async throws {
        try await withPlaybackHarness(trackCount: 3) { harness, tracks in
            var queueRequested = false

            await LibraryUI.handleTrackTap(
                tracks[1],
                in: {
                    queueRequested = true
                    return tracks
                },
                source: .album(id: "album-1"),
                playbackController: harness.controller,
            )

            #expect(queueRequested)
            #expect(harness.controller.latestSnapshot.state == .playing)
            #expect(harness.controller.latestSnapshot.currentTrack?.id == tracks[1].id)
            #expect(harness.controller.latestSnapshot.upcoming.map(\.id) == [tracks[2].id])
            #expect(harness.controller.latestSnapshot.source == .album(id: "album-1"))
        }
    }

    @Test
    func `Tapping a track while paused plays it immediately`() async throws {
        try await withPlaybackHarness(trackCount: 3) { harness, tracks in
            let started = await harness.controller.play(
                tracks: [tracks[0], tracks[1]],
                source: .library,
            )
            try #require(started)
            harness.controller.pause()
            try #require(harness.controller.latestSnapshot.state == .paused)

            await LibraryUI.handleTrackTap(
                tracks[2],
                in: { [tracks[2], tracks[1]] },
                source: .library,
                playbackController: harness.controller,
            )

            #expect(harness.controller.latestSnapshot.state == .playing)
            #expect(harness.controller.latestSnapshot.currentTrack?.id == tracks[2].id)
            #expect(harness.controller.latestSnapshot.upcoming.map(\.id) == [tracks[1].id])
        }
    }

    @Test
    func `Tapping the currently playing track rewinds it to zero`() async throws {
        try await withPlaybackHarness(trackCount: 2) { harness, tracks in
            let started = await harness.controller.play(tracks: tracks, source: .library)
            try #require(started)

            harness.engine.mockCurrentTime = CMTimeMakeWithSeconds(45, preferredTimescale: 600)
            harness.controller.musicPlayer(harness.player, didUpdateTime: 45, duration: 180)
            try #require(harness.controller.latestSnapshot.currentTime == 45)

            var queueRequested = false
            await LibraryUI.handleTrackTap(
                tracks[0],
                in: {
                    queueRequested = true
                    return []
                },
                source: .library,
                playbackController: harness.controller,
            )

            #expect(!queueRequested)
            #expect(harness.controller.latestSnapshot.state == .playing)
            #expect(harness.controller.latestSnapshot.currentTrack?.id == tracks[0].id)
            #expect(harness.controller.latestSnapshot.currentTime == 0)
            #expect(harness.controller.latestSnapshot.upcoming.map(\.id) == [tracks[1].id])

            for _ in 0 ..< 3 {
                await Task.yield()
            }
        }
    }

    @Test
    func `Tapping a different track not already next enqueues it as next`() async throws {
        try await withPlaybackHarness(trackCount: 3) { harness, tracks in
            let started = await harness.controller.play(
                tracks: [tracks[0], tracks[1]],
                source: .library,
            )
            try #require(started)

            // SPIndicatorView.present returns early when keyWindow is nil on headless hosts.
            var queueRequested = false
            await LibraryUI.handleTrackTap(
                tracks[2],
                in: {
                    queueRequested = true
                    return []
                },
                source: .library,
                playbackController: harness.controller,
            )

            #expect(!queueRequested)
            #expect(harness.controller.latestSnapshot.state == .playing)
            #expect(harness.controller.latestSnapshot.currentTrack?.id == tracks[0].id)
            #expect(harness.controller.latestSnapshot.upcoming.map(\.id) == [tracks[2].id, tracks[1].id])
        }
    }

    @Test
    func `Tapping a track already queued as next skips to it`() async throws {
        try await withPlaybackHarness(trackCount: 3) { harness, tracks in
            let started = await harness.controller.play(tracks: tracks, source: .library)
            try #require(started)

            var queueRequested = false
            await LibraryUI.handleTrackTap(
                tracks[1],
                in: {
                    queueRequested = true
                    return []
                },
                source: .library,
                playbackController: harness.controller,
            )

            #expect(!queueRequested)
            #expect(harness.controller.latestSnapshot.state == .playing)
            #expect(harness.controller.latestSnapshot.currentTrack?.id == tracks[1].id)
            #expect(harness.controller.latestSnapshot.upcoming.map(\.id) == [tracks[2].id])
        }
    }

    // MARK: - Info.plist Document Types

    @Test
    func `CFBundleDocumentTypes registers M4A audio and no unexpected document types`() throws {
        let documentTypes = try #require(
            Bundle(for: AppDelegate.self).object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]],
        )
        let registered = Set(documentTypes.flatMap { entry -> [String] in
            guard let types = entry["LSItemContentTypes"] as? [String], !types.isEmpty else {
                return []
            }
            return types
        })
        let allowed = Set([
            "com.apple.m4a-audio",
            "wiki.qaq.museamp.musiclist",
            "wiki.qaq.museamp.subsonicconfig",
        ])

        #expect(registered.contains("com.apple.m4a-audio"))
        #expect(registered.subtracting(allowed).isEmpty)
    }

    // MARK: - Search Multi-Select & Popup Dismissal

    @Test
    func `SongsViewController selectedTracks includes selected search result rows`() throws {
        try withEnvironment { _, environment in
            let controller = SongsViewController(environment: environment)
            controller.loadViewIfNeeded()

            let primary = LibrarySongRow(makeMockTrack(trackID: "primary-1", title: "Primary"))
            let searchOnly = LibrarySongRow(makeMockTrack(trackID: "search-1", title: "Search Only"))
            controller.allSongs = [primary]
            controller.songsByID = [primary.trackID: primary]
            controller.searchSongsByID = [searchOnly.trackID: searchOnly]

            controller.applyListSnapshot(
                section: .searchResults,
                items: [.primary(primary.trackID), .searchResult(searchOnly.trackID)],
                animatingDifferences: false,
            )
            controller.setEditing(true, animated: false)
            controller.tableView.selectRow(at: IndexPath(row: 0, section: 0), animated: false, scrollPosition: .none)
            controller.tableView.selectRow(at: IndexPath(row: 1, section: 0), animated: false, scrollPosition: .none)

            #expect(Set(controller.selectedTracks().map(\.trackID)) == Set(["primary-1", "search-1"]))
        }
    }

    @Test
    func `PlaybackPopupCoordinator dismisses bar during paging cooldown and honors dismissesWhenOpen`() async throws {
        try await withAsyncEnvironment { _, environment in
            let scene = try #require(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            )

            @MainActor
            func makeHostedCoordinator(
                dismissesWhenOpen: Bool,
                onOpenStateChanged: @escaping (_ isOpen: Bool, _ isFinished: Bool) -> Void = { _, _ in },
            ) -> (UIWindow, UIViewController, PlaybackPopupCoordinator<UIViewController>) {
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
                let container = UIViewController()
                window.rootViewController = container
                window.isHidden = false
                let coordinator = PlaybackPopupCoordinator<UIViewController>(
                    environment: environment,
                    container: container,
                    presenter: container,
                    dismissesWhenOpen: dismissesWhenOpen,
                    isActive: { true },
                    makeContent: { UIViewController() },
                    prepareContentForOpen: { _ in },
                    activeNavigationController: { nil },
                    onOpenStateChanged: onOpenStateChanged,
                )
                container.popupPresentationDelegate = coordinator
                return (window, container, coordinator)
            }

            // Clearing the track during the 500 ms paging cooldown still dismisses the bar.
            do {
                let (window, container, coordinator) = makeHostedCoordinator(dismissesWhenOpen: false)
                defer {
                    coordinator.unbind()
                    window.isHidden = true
                    window.rootViewController = nil
                }
                coordinator.present(openFullscreen: false, animated: false)
                try #require(container.popupPresentationState == .barPresented)

                let previous = LNPopupItem()
                previous.userInfo = ["queueIndex": 0]
                let next = LNPopupItem()
                next.userInfo = ["queueIndex": 1]
                coordinator.popupBar(container.popupBar, didDisplay: next, previous: previous)

                coordinator.syncPresentation(with: .empty)
                var attempts = 0
                while container.popupPresentationState != .barHidden, attempts < 80 {
                    attempts += 1
                    try await Task.sleep(for: .milliseconds(50))
                }
                #expect(container.popupPresentationState == .barHidden)
            }

            // Compact (`dismissesWhenOpen: false`) keeps an open popup open; relaxed (`true`) dismisses it.
            for dismissesWhenOpen in [false, true] {
                var openStateEvents: [(isOpen: Bool, isFinished: Bool)] = []
                let (window, container, coordinator) = makeHostedCoordinator(
                    dismissesWhenOpen: dismissesWhenOpen,
                ) { isOpen, isFinished in
                    openStateEvents.append((isOpen, isFinished))
                }
                defer {
                    coordinator.unbind()
                    window.isHidden = true
                    window.rootViewController = nil
                }
                coordinator.present(openFullscreen: true, animated: false)
                try #require(container.popupPresentationState == .open)
                openStateEvents.removeAll()

                coordinator.syncPresentation(with: .empty)
                if dismissesWhenOpen {
                    var attempts = 0
                    while container.popupPresentationState != .barHidden, attempts < 80 {
                        attempts += 1
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    #expect(container.popupPresentationState == .barHidden)
                    #expect(!coordinator.isOpen)
                } else {
                    // Wait past LNPopupController's 0.5 s close transition so an erroneous
                    // animated dismiss cannot hide behind a stale public presentation state.
                    try await Task.sleep(for: .milliseconds(750))
                    #expect(container.popupPresentationState == .open)
                    #expect(!openStateEvents.contains { !$0.isOpen })
                }
            }
        }
    }

    // MARK: - Helpers

    private struct PlaybackHarness {
        let controller: PlaybackController
        let player: MuseAmpPlayerKit.MusicPlayer
        let engine: InvariantTestPlaybackEngine
    }

    private func withEnvironment(
        _ body: @MainActor (TestLibrarySandbox, AppEnvironment) throws -> Void,
    ) throws {
        let sandbox = TestLibrarySandbox()
        let baseDirectory = sandbox.baseDirectory
        defer { try? FileManager.default.removeItem(at: baseDirectory) }
        do {
            let environment = sandbox.makeEnvironment()
            try body(sandbox, environment)
        }
    }

    private func withAsyncEnvironment(
        _ body: @MainActor (TestLibrarySandbox, AppEnvironment) async throws -> Void,
    ) async throws {
        let sandbox = TestLibrarySandbox()
        let baseDirectory = sandbox.baseDirectory
        defer { try? FileManager.default.removeItem(at: baseDirectory) }
        do {
            let database = try sandbox.makeDatabase()
            let environment = AppEnvironment(databaseManager: database.databaseManager)
            try await body(sandbox, environment)
        }
    }

    private func withPlaybackHarness(
        trackCount: Int,
        _ body: @MainActor (PlaybackHarness, [PlaybackTrack]) async throws -> Void,
    ) async throws {
        let sandbox = TestLibrarySandbox()
        let baseDirectory = sandbox.baseDirectory
        defer { try? FileManager.default.removeItem(at: baseDirectory) }
        try await runPlaybackHarness(in: sandbox, trackCount: trackCount, body)
    }

    private func runPlaybackHarness(
        in sandbox: TestLibrarySandbox,
        trackCount: Int,
        _ body: @MainActor (PlaybackHarness, [PlaybackTrack]) async throws -> Void,
    ) async throws {
        let locations = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try locations.ensureDirectoriesExist()
        let database = try sandbox.makeDatabase()
        let engine = InvariantTestPlaybackEngine()
        let player = MuseAmpPlayerKit.MusicPlayer(engine: engine)
        let controller = PlaybackController(
            database: database,
            metadataReader: EmbeddedMetadataReader(),
            paths: locations,
            playlistStore: PlaylistStore(database: database),
            player: player,
        )
        controller.setUIPublishingSuspended(false)
        defer { controller.stop() }

        let tracks = try (0 ..< trackCount).map { index in
            let url = try makeLocalAudioFile(
                locations: locations,
                relativePath: "Artist/Album/Track-\(index).wav",
            )
            return PlaybackTrack(
                id: "track-\(index)",
                title: "Track \(index)",
                artistName: "Artist",
                albumName: "Album",
                localFileURL: url,
            )
        }

        let harness = PlaybackHarness(controller: controller, player: player, engine: engine)
        try await body(harness, tracks)
    }

    private func makeAlbumDetailController(
        environment: AppEnvironment,
        tracks: [CatalogSong],
    ) -> AlbumDetailViewController {
        let album = CatalogAlbum(
            id: "album-1",
            type: "albums",
            href: nil,
            attributes: CatalogAlbumAttributes(
                artistName: "Artist",
                name: "Album",
            ),
            relationships: nil,
        )
        let controller = AlbumDetailViewController(reference: AlbumReference(album: album), environment: environment)
        controller.tracks = tracks
        return controller
    }

    private func makeCatalogSong(id: String, name: String) -> CatalogSong {
        CatalogSong(
            id: id,
            type: "songs",
            href: nil,
            attributes: CatalogSongAttributes(
                name: name,
                artistName: "Artist",
                albumName: "Album",
            ),
            relationships: nil,
        )
    }

    private func findAction(titled title: String, in menu: UIMenu) -> UIAction? {
        for element in menu.children {
            if let action = element as? UIAction, action.title == title {
                return action
            }
            if let submenu = element as? UIMenu, let match = findAction(titled: title, in: submenu) {
                return match
            }
        }
        return nil
    }

    private func collectActionTitles(in elements: [UIMenuElement]) -> [String] {
        var titles: [String] = []
        for element in elements {
            if let action = element as? UIAction {
                titles.append(action.title)
            } else if let submenu = element as? UIMenu {
                titles.append(contentsOf: collectActionTitles(in: submenu.children))
            }
        }
        return titles
    }

    private func captureUncachedDeferredMenuElements<T>(
        _ build: @MainActor () -> T,
    ) throws -> (result: T, providerCount: Int, elements: [UIMenuElement]) {
        let originalMethod = try #require(class_getClassMethod(
            UIDeferredMenuElement.self,
            #selector(UIDeferredMenuElement.uncached(_:)),
        ))
        let swizzledMethod = try #require(class_getClassMethod(
            UIDeferredMenuElement.self,
            #selector(UIDeferredMenuElement.museAmpTests_elementWithUncachedProvider(_:)),
        ))
        DeferredMenuCapture.providers.removeAll()
        defer { DeferredMenuCapture.providers.removeAll() }

        let result: T
        do {
            method_exchangeImplementations(originalMethod, swizzledMethod)
            defer { method_exchangeImplementations(originalMethod, swizzledMethod) }
            result = build()
        }

        let providers = DeferredMenuCapture.providers
        DeferredMenuCapture.providers.removeAll()
        var elements: [UIMenuElement] = []
        for provider in providers {
            provider { resolved in
                elements.append(contentsOf: resolved)
            }
        }
        return (result, providers.count, elements)
    }

    private func makeLocalAudioFile(
        locations: LibraryPaths,
        relativePath: String,
    ) throws -> URL {
        let fileURL = locations.absoluteAudioURL(for: relativePath)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try makeSilentWAVData().write(to: fileURL)
        return fileURL
    }

    private func makeSilentWAVData(
        sampleRate: UInt32 = 8000,
        duration: TimeInterval = 0.25,
    ) -> Data {
        let channelCount: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = UInt32(bitsPerSample / 8)
        let frameCount = UInt32(max(Int((Double(sampleRate) * duration).rounded()), 1))
        let byteRate = sampleRate * UInt32(channelCount) * bytesPerSample
        let blockAlign = channelCount * UInt16(bytesPerSample)
        let dataSize = frameCount * UInt32(blockAlign)
        let riffChunkSize = 36 + dataSize

        var data = Data()
        data.append(Data("RIFF".utf8))
        data.append(littleEndianBytes(riffChunkSize))
        data.append(Data("WAVE".utf8))
        data.append(Data("fmt ".utf8))
        data.append(littleEndianBytes(UInt32(16)))
        data.append(littleEndianBytes(UInt16(1)))
        data.append(littleEndianBytes(channelCount))
        data.append(littleEndianBytes(sampleRate))
        data.append(littleEndianBytes(byteRate))
        data.append(littleEndianBytes(blockAlign))
        data.append(littleEndianBytes(bitsPerSample))
        data.append(Data("data".utf8))
        data.append(littleEndianBytes(dataSize))
        data.append(Data(count: Int(dataSize)))
        return data
    }

    private func littleEndianBytes<T: FixedWidthInteger>(_ value: T) -> Data {
        var littleEndianValue = value.littleEndian
        return Data(bytes: &littleEndianValue, count: MemoryLayout<T>.size)
    }
}

private typealias UncachedMenuProvider = (@escaping ([UIMenuElement]) -> Void) -> Void

@MainActor
private enum DeferredMenuCapture {
    static var providers: [UncachedMenuProvider] = []
}

private extension UIDeferredMenuElement {
    @objc dynamic class func museAmpTests_elementWithUncachedProvider(
        _ elementProvider: @escaping UncachedMenuProvider,
    ) -> UIDeferredMenuElement {
        DeferredMenuCapture.providers.append(elementProvider)
        return museAmpTests_elementWithUncachedProvider(elementProvider)
    }
}

@MainActor
private final class InvariantTestPlaybackEngine: AudioPlaybackEngine {
    var mockCurrentTime: CMTime = .zero
    var mockCurrentItem: AVPlayerItem?

    var currentAVItem: AVPlayerItem? {
        mockCurrentItem
    }

    var mediaCenterPlayer: AVPlayer? {
        nil
    }

    func replaceCurrentItem(with item: AVPlayerItem?) {
        mockCurrentItem = item
    }

    func play() {}

    func pause() {}

    func seek(to time: CMTime) async -> Bool {
        mockCurrentTime = time
        return true
    }

    func currentTime() -> CMTime {
        mockCurrentTime
    }

    func addPeriodicTimeObserver(
        forInterval _: CMTime,
        queue _: DispatchQueue?,
        using _: @escaping @Sendable (CMTime) -> Void,
    ) -> Any {
        "repo-invariants-time-observer" as NSString
    }

    func removeTimeObserver(_: Any) {}

    func preloadNextItem(_: AVPlayerItem?) {}

    func advanceToPreloadedItem() -> Bool {
        false
    }

    func clearPreloadedReference() {}
}
