import Foundation
import LNPopupController
@testable import MuseAmp
import MuseAmpPlayerKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct PlaybackPopupCoordinatorTests {
    @Test
    func `the mini player's Next follows a repeat mode change on the last song`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let container = UIViewController()
        let coordinator = makeCoordinator(environment: environment, container: container)
        let tracks = try makeSilentTracks(count: 1, in: sandbox)
        environment.playbackController.snapshot = makeSnapshot(queue: tracks, playerIndex: 0)
        coordinator.bind()
        defer { coordinator.unbind() }
        func nextItem() -> UIBarButtonItem? {
            container.popupBar.popupItem?.barButtonItems?.last
        }
        try await waitUntil(nextItem()?.isEnabled == false)

        environment.playbackController.snapshot = makeSnapshot(
            queue: tracks,
            playerIndex: 0,
            repeatMode: .queue,
        )

        try await waitUntil(nextItem()?.isEnabled == true)
    }

    @Test
    func `the mini player loads artwork again after a load was cut off`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let container = UIViewController()
        let coordinator = makeCoordinator(environment: environment, container: container)
        let loader = HeldArtworkLoader()
        coordinator.loadRemoteArtwork = { await loader.load($0) }
        environment.playbackController.snapshot = try makeSnapshot(
            queue: [makeRemoteArtworkTrack()],
            playerIndex: 0,
        )
        coordinator.bind()
        defer { coordinator.unbind() }
        coordinator.prepareContent()
        try await waitUntil(loader.requestCount == 1)

        // Folding the iPhone Duo releases one layout's Now Playing while its
        // artwork is still loading.
        coordinator.releaseContent()
        loader.finish(with: nil)
        coordinator.prepareContent()
        try await waitUntil(loader.requestCount == 2)
        let artwork = makeImage()
        loader.finish(with: artwork)

        try await waitUntil(container.popupBar.popupItem?.image === artwork)
    }

    @Test
    func `the mini player loads artwork again after a load failed`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let container = UIViewController()
        let coordinator = makeCoordinator(environment: environment, container: container)
        let loader = HeldArtworkLoader()
        coordinator.loadRemoteArtwork = { await loader.load($0) }
        let snapshot = try makeSnapshot(queue: [makeRemoteArtworkTrack()], playerIndex: 0)
        environment.playbackController.snapshot = snapshot
        coordinator.bind()
        defer { coordinator.unbind() }
        coordinator.prepareContent()
        try await waitUntil(loader.requestCount == 1)
        loader.finish(with: nil)

        let artwork = makeImage()
        let deadline = Date().addingTimeInterval(30)
        while loader.requestCount < 2, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
            coordinator.updateItem(using: snapshot)
        }
        try #require(loader.requestCount == 2)
        loader.finish(with: artwork)

        try await waitUntil(container.popupBar.popupItem?.image === artwork)
    }

    // MARK: - Helpers

    private func makeCoordinator(
        environment: AppEnvironment,
        container: UIViewController,
    ) -> PlaybackPopupCoordinator<UIViewController> {
        PlaybackPopupCoordinator<UIViewController>(
            environment: environment,
            container: container,
            presenter: container,
            animatesInitialPresentation: false,
            isActive: { true },
            makeContent: { UIViewController() },
            prepareContentForOpen: { _ in },
            activeNavigationController: { nil },
            onOpenStateChanged: { _, _ in },
        )
    }

    private func makeRemoteArtworkTrack() throws -> PlaybackTrack {
        try PlaybackTrack(
            id: "remote",
            title: "Remote",
            artistName: "Artist",
            artworkURL: #require(URL(string: "https://example.invalid/cover.jpg")),
            durationInSeconds: 180,
        )
    }

    private func makeSnapshot(
        queue: [PlaybackTrack],
        playerIndex: Int,
        repeatMode: RepeatMode = .off,
    ) -> PlaybackSnapshot {
        PlaybackSnapshot(
            state: .playing,
            queue: queue,
            playerIndex: playerIndex,
            currentTime: 0,
            duration: 180,
            repeatMode: repeatMode,
            shuffled: false,
            source: .library,
            isCurrentTrackLiked: false,
            outputDevice: nil,
        )
    }

    private func makeImage() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor.systemRed.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 32, width: 64, height: 32))
        }
    }
}

/// Holds every artwork load until `finish(with:)`.
@MainActor
private final class HeldArtworkLoader {
    private(set) var requestCount = 0
    private var held: [CheckedContinuation<UIImage?, Never>] = []

    func load(_: URL) async -> UIImage? {
        requestCount += 1
        return await withCheckedContinuation { held.append($0) }
    }

    func finish(with image: UIImage?) {
        let loads = held
        held = []
        loads.forEach { $0.resume(returning: image) }
    }
}
