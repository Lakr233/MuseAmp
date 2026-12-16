import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct PlaylistDetailRefreshTests {
    @Test
    func `the footer follows a song that is removed while the page is open`() async throws {
        try await withPlaylistPage { controller, environment, _ in
            await waitUntil("the footer is shown") { !footerTexts(of: controller).isEmpty }
            #expect(footerTexts(of: controller) == [LibrarySummaryText.songsAndDuration(count: 3, seconds: 180)])

            environment.playlistStore.removeSong(at: 0, from: controller.playlistID)

            await waitUntil("the footer counts two songs") {
                footerTexts(of: controller) == [LibrarySummaryText.songsAndDuration(count: 2, seconds: 120)]
            }
        }
    }

    /// The table view of the Mac test host loads its rows again after every
    /// change. The one on iOS does not, so this looks at the snapshot itself.
    @Test
    func `rows that stay are configured again`() async throws {
        try await withPlaylistPage { controller, environment, _ in
            let current = controller.dataSource.snapshot()
            let songItems = current.itemIdentifiers(inSection: .tracks)
            var playlist = try #require(controller.playlist)
            playlist.songs.removeFirst()
            playlist.songs.append(PlaylistEntry(trackID: "added", title: "Added", artistName: "Artist"))
            _ = try environment.playlistStore.send(.importLegacyPlaylists([playlist]))
            environment.playlistStore.reload()

            let snapshot = controller.makeSnapshot(replacing: current)

            #expect(snapshot.itemIdentifiers(inSection: .tracks).count == 3)
            #expect(snapshot.reconfiguredItemIdentifiers == songItems.dropFirst() + [.footer])
        }
    }

    @Test
    func `a row and the footer follow song details that change in place`() async throws {
        try await withPlaylistPage { controller, environment, _ in
            await waitUntil("the footer is shown") { !footerTexts(of: controller).isEmpty }
            var playlist = try #require(controller.playlist)
            let song = playlist.songs[0]
            playlist.songs[0] = PlaylistEntry(
                entryID: song.entryID,
                trackID: song.trackID,
                title: "Corrected Title",
                artistName: song.artistName,
                durationMillis: 240_000,
            )

            _ = try environment.playlistStore.send(.importLegacyPlaylists([playlist]))

            await waitUntil("the row shows the new title") {
                controller.tableView.visibleCells.contains { $0.labelTexts.contains("Corrected Title") }
            }
            await waitUntil("the footer adds up the new length") {
                footerTexts(of: controller) == [LibrarySummaryText.songsAndDuration(count: 3, seconds: 360)]
            }
        }
    }

    @Test
    func `removing a song from the page removes its row once`() async throws {
        try await withPlaylistPage { controller, environment, _ in
            let song = try #require(controller.playlist?.songs.first)

            controller.removeSongFromPlaylist(song)

            let remaining = controller.dataSource.snapshot().itemIdentifiers(inSection: .tracks)
            #expect(remaining.count == 2)
            #expect(!remaining.contains(.song(entryID: song.entryID, trackID: song.trackID)))
            #expect(environment.playlistStore.playlist(for: controller.playlistID)?.songs.count == 2)
        }
    }

    @Test
    func `the menu button is kept when the playlist changes`() async throws {
        try await withPlaylistPage { controller, environment, _ in
            let button = try #require(controller.navigationItem.rightBarButtonItem)

            environment.playlistStore.renamePlaylist(id: controller.playlistID, name: "Renamed")
            controller.refreshDownloadStateUI()

            #expect(controller.title == "Renamed")
            #expect(controller.navigationItem.rightBarButtonItem === button)
        }
    }

    @Test
    func `the cover stays on screen while the page refreshes`() async throws {
        try await withPlaylistPage { controller, environment, trackIDs in
            let artworkURL = environment.paths.artworkCacheURL(for: trackIDs[0])
            try writeArtwork(.red, to: artworkURL)
            postArtworkUpdate(trackIDs: [trackIDs[0]])
            await waitUntil("the cover appears once there is artwork") { controller.headerArtworkImage != nil }
            let cover = controller.headerArtworkImage

            controller.refreshDownloadStateUI()

            #expect(controller.headerArtworkImage === cover)
        }
    }

    @Test
    func `the cover follows artwork that is replaced`() async throws {
        try await withPlaylistPage { controller, environment, trackIDs in
            let artworkURL = environment.paths.artworkCacheURL(for: trackIDs[0])
            try writeArtwork(.blue, to: artworkURL)
            postArtworkUpdate(trackIDs: [trackIDs[0]])
            await waitUntil("the cover appears") { controller.headerArtworkImage != nil }

            try writeArtwork(.red, to: artworkURL)
            postArtworkUpdate(trackIDs: [trackIDs[0]])

            await waitUntil("the cover shows the new artwork") { controller.headerArtworkImage?.isRed() == true }
        }
    }

    // MARK: - Helpers

    private func withPlaylistPage(
        _ body: @MainActor (PlaylistDetailViewController, AppEnvironment, [String]) async throws -> Void,
    ) async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        // The cover cache is shared by every environment of the test host,
        // so the tracks need names no other test uses.
        let trackIDs = (0 ..< 3).map { _ in "detail-\(UUID().uuidString)" }
        let playlist = environment.playlistStore.importPlaylist(
            name: "Playlist",
            entries: trackIDs.map { trackID in
                PlaylistEntry(trackID: trackID, title: trackID, artistName: "Artist", durationMillis: 60000)
            },
        )
        let controller = PlaylistDetailViewController(playlistID: playlist.id, environment: environment)
        try await withWindow(showing: UINavigationController(rootViewController: controller)) { _ in
            try await body(controller, environment, trackIDs)
        }
        withExtendedLifetime(sandbox) {}
    }

    private func footerTexts(of controller: PlaylistDetailViewController) -> [String] {
        controller.tableView.layoutIfNeeded()
        return controller.tableView.visibleCells
            .compactMap { $0 as? DetailFooterCell }
            .flatMap(\.labelTexts)
    }

    private func writeArtwork(_ color: UIColor, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #require(UIImage.solid(color).jpegData(compressionQuality: 0.9)).write(to: url, options: .atomic)
    }

    private func postArtworkUpdate(trackIDs: [String]) {
        NotificationCenter.default.post(
            name: .artworkDidUpdate,
            object: nil,
            userInfo: [AppNotificationUserInfoKey.trackIDs: trackIDs],
        )
    }
}
