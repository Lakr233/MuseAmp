import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct ArtworkImageReloadTests {
    @Test
    func `an image view loads artwork that was replaced under the same URL`() async throws {
        let sandbox = TestLibrarySandbox()
        let url = sandbox.baseDirectory.appendingPathComponent("artwork-\(UUID().uuidString).jpg")
        try #require(UIImage.solid(.blue).jpegData(compressionQuality: 0.9)).write(to: url, options: .atomic)
        let imageView = MuseAmpImageView()
        imageView.loadImage(url: url)
        await waitUntil("the first artwork loads") { imageView.imageView.image != nil }
        #expect(imageView.imageView.image?.isRed() == false)

        try #require(UIImage.solid(.red).jpegData(compressionQuality: 0.9)).write(to: url, options: .atomic)
        imageView.loadImage(url: url)

        #expect(imageView.imageView.image != nil, "the old artwork stays until the new one is ready")
        await waitUntil("the new artwork loads") { imageView.imageView.image?.isRed() == true }
    }

    @Test
    func `new artwork is announced for the playlists that contain the song`() async {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let store = environment.playlistStore
        let affected = store.importPlaylist(
            name: "Affected",
            entries: [PlaylistEntry(trackID: "cover-1", title: "Song", artistName: "Artist")],
        )
        store.importPlaylist(
            name: "Other",
            entries: [PlaylistEntry(trackID: "cover-2", title: "Song", artistName: "Artist")],
        )
        store.importPlaylist(
            name: "Own cover",
            coverImageData: UIImage.solid(.red).pngData(),
            entries: [PlaylistEntry(trackID: "cover-1", title: "Song", artistName: "Artist")],
        )
        var announced: [[UUID]] = []
        let observer = NotificationCenter.default.addObserver(
            forName: .playlistArtworkDidUpdate,
            object: store,
            queue: .main,
        ) { notification in
            let playlistIDs = notification.userInfo?[AppNotificationUserInfoKey.playlistIDs] as? [UUID] ?? []
            MainActor.assumeIsolated {
                announced.append(playlistIDs)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        NotificationCenter.default.post(
            name: .artworkDidUpdate,
            object: nil,
            userInfo: [AppNotificationUserInfoKey.trackIDs: ["cover-1"]],
        )

        await waitUntil("the playlist is announced") { !announced.isEmpty }
        #expect(announced == [[affected.id]])
    }
}
