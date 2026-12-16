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
}
