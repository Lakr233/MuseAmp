import AVFoundation
import CoreMedia
import Foundation
import LNPopupController
@testable import MuseAmp
import MuseAmpDatabaseKit
@testable import MuseAmpPlayerKit
import SubsonicClientKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct RepoInvariantsTests {
    // MARK: - Album Detail Menu

    /// The album page's "…" is the host's (plan §4.5), planned from the
    /// songs the page shows: Download All Songs turns into a disabled All
    /// Downloaded once every song is on this device.
    @Test
    func `the album page's More reflects whether every song is downloaded`() async throws {
        try await withAsyncEnvironment { sandbox, environment in
            let firstSong = makeCatalogSong(id: "track-1", name: "Track 1")
            let secondSong = makeCatalogSong(id: "track-2", name: "Track 2")
            let controller = makeAlbumDetailController(
                environment: environment,
                tracks: [firstSong, secondSong],
            )
            let downloadAll = {
                MenuFixtures.item(.downloadAll, in: controller.menus.plan(
                    controller.albumMenuSubject,
                    surface: .pageButton,
                    knownSongs: controller.knownAlbumSongs,
                ))
            }

            #expect(downloadAll()?.title == String(localized: "Download All Songs"))
            #expect(downloadAll()?.isDisabled == false)

            for song in [firstSong, secondSong] {
                _ = try await sandbox.ingestTrack(
                    makeMockTrack(
                        trackID: song.id,
                        relativePath: "Artist/Album/\(song.attributes.name).m4a",
                        title: song.attributes.name,
                    ),
                    into: environment.libraryDatabase,
                )
                let isLast = song.id == secondSong.id
                #expect(
                    downloadAll()?.title == (isLast ? String(localized: "All Downloaded") : String(localized: "Download All Songs")),
                )
                #expect(downloadAll()?.isDisabled == isLast)
            }
        }
    }

    /// Add to Playlist is planned when the menu opens, so a playlist made
    /// after the page opened shows; New Playlist… comes last.
    @Test
    func `the album page's Add to Playlist lists every playlist, then New Playlist…`() throws {
        try withEnvironment { _, environment in
            let controller = makeAlbumDetailController(
                environment: environment,
                tracks: [makeCatalogSong(id: "track-1", name: "Track 1")],
            )
            let playlist = environment.playlistStore.createPlaylist(name: "Road Trip")
            let later = environment.playlistStore.createPlaylist(name: "Later")

            let outline = controller.menus.plan(
                controller.albumMenuSubject,
                surface: .pageButton,
                knownSongs: controller.knownAlbumSongs,
            ).outline(expandingSubmenus: true)
            #expect(outline.contains(playlist.name))
            #expect(outline.contains(later.name))
            #expect(outline.contains("] [\(String(localized: "New Playlist…"))]}"), "\(outline)")
        }
    }

    @Test
    func `the album page plays the downloaded songs of a partly downloaded album in album order`() async throws {
        try await withAsyncEnvironment { sandbox, environment in
            let songs = (1 ... 3).map { makeCatalogSong(id: "track-\($0)", name: "Track \($0)") }
            let controller = makeAlbumDetailController(environment: environment, tracks: songs)
            // The page hands its songs to the host, which builds the
            // tracks (review-p3 L5).
            let playable = { controller.menus.playableTracks(for: controller.albumSongs()).map(\.id) }
            #expect(playable().isEmpty)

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

            // One query for the files, album order kept.
            #expect(playable() == ["track-2", "track-3"])
        }
    }

    // MARK: - Song Tap Contract

    @Test
    func `Tapping a track while idle plays it immediately with the provided queue`() async throws {
        try await withPlaybackHarness(trackCount: 3) { harness, tracks in
            var queueRequested = false

            await harness.controller.performPrimaryAction(
                on: tracks[1],
                in: {
                    queueRequested = true
                    return tracks
                },
                source: .album(id: "album-1"),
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

            await harness.controller.performPrimaryAction(
                on: tracks[2],
                in: { [tracks[2], tracks[1]] },
                source: .library,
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
            await harness.controller.performPrimaryAction(
                on: tracks[0],
                in: {
                    queueRequested = true
                    return []
                },
                source: .library,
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
            await harness.controller.performPrimaryAction(
                on: tracks[2],
                in: {
                    queueRequested = true
                    return []
                },
                source: .library,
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
            await harness.controller.performPrimaryAction(
                on: tracks[1],
                in: {
                    queueRequested = true
                    return []
                },
                source: .library,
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

    // MARK: - Popup Dismissal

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
        // A catalog album: only a server album offers Download All.
        let album = CatalogAlbum(
            id: "1001",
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
