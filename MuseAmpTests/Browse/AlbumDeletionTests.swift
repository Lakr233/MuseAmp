@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct AlbumDeletionTests {
    @Test
    func `swiping to delete an album asks before anything is removed`() async throws {
        try await withAlbumList { controller, environment in
            let album = try #require(controller.albums.first)
            let configuration = try #require(controller.buildTrailingSwipeActions(for: .primary(album.id)))
            let delete = try #require(configuration.actions.first)

            delete.handler(delete, UIView()) { _ in }

            // The alert counts the album's songs, which are read first.
            await waitUntil("the alert shows", timeout: .seconds(60)) { controller.presentedViewController is UIAlertController }
            let alert = try #require(controller.presentedViewController as? UIAlertController)
            #expect(alert.preferredAction?.style == .destructive)
            let remainingTracks = try environment.libraryDatabase.allTracks()
            #expect(remainingTracks.count == 2)
        }
    }

    @Test
    func `deleting an album removes a song whose file is gone too (review-p3 M5)`() async throws {
        try await withAlbumList { controller, environment in
            let missing = try #require(environment.libraryDatabase.allTracks().first)
            try FileManager.default.removeItem(at: environment.paths.absoluteAudioURL(for: missing.relativePath))
            let album = try #require(controller.albums.first)
            let configuration = try #require(controller.buildTrailingSwipeActions(for: .primary(album.id)))
            let delete = try #require(configuration.actions.first)

            delete.handler(delete, UIView()) { _ in }

            await waitUntil("the alert shows", timeout: .seconds(60)) { controller.presentedViewController is UIAlertController }
            let alert = try #require(controller.presentedViewController as? UIAlertController)
            // The question counts both songs, and Delete removes both.
            #expect(alert.message?.contains("2") == true)
            await tap(String(localized: "Delete from Library"), in: alert)
            await waitUntil("the album's songs are gone", timeout: .seconds(60)) {
                (try? environment.libraryDatabase.allTracks().isEmpty) == true
            }
            #expect(try environment.libraryDatabase.allTracks().isEmpty)
        }
    }

    /// Select mode's "…" hands Delete to the host, which counts the songs
    /// it deletes before it asks (plan §6.3).
    @Test
    func `deleting selected albums asks first with their songs and stays in Select mode`() async throws {
        try await withAlbumList { controller, environment in
            controller.performPageCommand(.select)
            #expect(controller.isEditing)
            controller.tableView.selectRow(at: IndexPath(row: 0, section: 0), animated: false, scrollPosition: .none)
            let selection = try #require(controller.currentSelection())
            #expect(selection.count == 1)

            #expect(controller.menus.performFirstOffered([.deleteFromLibrary], on: .selection(selection)))

            await waitUntil("the alert shows") { controller.presentedViewController is UIAlertController }
            let alert = try #require(controller.presentedViewController as? UIAlertController)
            #expect(alert.preferredAction?.style == .destructive)
            #expect(alert.message?.contains("2") == true, "\(alert.message ?? "")")
            #expect(controller.isEditing)
            let remainingTracks = try environment.libraryDatabase.allTracks()
            #expect(remainingTracks.count == 2)
        }
    }

    private func withAlbumList(
        _ body: @MainActor (SongLibraryViewController, AppEnvironment) async throws -> Void,
    ) async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        for trackID in ["delete-1", "delete-2"] {
            try await sandbox.ingestTrack(
                makeMockTrack(trackID: trackID, relativePath: "Artist/Album/\(trackID).m4a", title: trackID),
                into: environment.libraryDatabase,
            )
        }

        let controller = SongLibraryViewController(environment: environment)
        try await withWindow(showing: UINavigationController(rootViewController: controller)) { window in
            controller.reloadAlbums(animatingDifferences: false)
            await waitUntil("the album is listed", timeout: .seconds(60)) { controller.tableView.numberOfSections > 0 }
            window.layoutIfNeeded()
            try await body(controller, environment)
        }
        withExtendedLifetime(sandbox) {}
    }
}
