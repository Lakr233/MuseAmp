@testable import MuseAmp
import MuseAmpPlayerKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct NowPlayingCompactControllerTests {
    @Test
    func `Now playing updates presentation state when track changes`() throws {
        let sandbox = TestLibrarySandbox()
        let controller = NowPlayingCompactController(environment: sandbox.makeEnvironment())
        controller.loadViewIfNeeded()

        let firstArtworkURL = try makeArtworkFile(
            in: sandbox.baseDirectory,
            name: "first-artwork.png",
            color: UIColor(red: 1, green: 0, blue: 0, alpha: 1),
        )
        let secondArtworkURL = try makeArtworkFile(
            in: sandbox.baseDirectory,
            name: "second-artwork.png",
            color: UIColor(red: 0, green: 0, blue: 1, alpha: 1),
        )

        let firstSnapshot = makeNowPlayingSnapshot(
            trackID: "track-1",
            title: "Track 1",
            artworkURL: firstArtworkURL,
        )
        let secondSnapshot = makeNowPlayingSnapshot(
            trackID: "track-2",
            title: "Track 2",
            artworkURL: secondArtworkURL,
        )

        controller.applyPresentationSnapshot(firstSnapshot)
        controller.applyPresentationSnapshot(secondSnapshot)

        #expect(controller.currentPresentation.currentTrack?.id == "track-2")
        #expect(controller.artworkBackgroundCoordinator.lastBackgroundSource == .artwork(url: secondArtworkURL))
    }

    @Test
    func `Resuming after the queue ended while suspended switches the background to idle`() throws {
        let sandbox = TestLibrarySandbox()
        let controller = NowPlayingCompactController(environment: sandbox.makeEnvironment())
        controller.loadViewIfNeeded()

        let artworkURL = try makeArtworkFile(
            in: sandbox.baseDirectory,
            name: "last-artwork.png",
            color: UIColor(red: 1, green: 0.5, blue: 0, alpha: 1),
        )
        controller.applyPresentationSnapshot(makeNowPlayingSnapshot(
            trackID: "track-last",
            title: "Last Track",
            artworkURL: artworkURL,
        ))
        #expect(controller.artworkBackgroundCoordinator.lastBackgroundSource == .artwork(url: artworkURL))

        controller.setInterfaceSuspended(true)
        controller.applyPresentationSnapshot(.empty)
        #expect(controller.artworkBackgroundCoordinator.lastBackgroundSource == .artwork(url: artworkURL))

        controller.setInterfaceSuspended(false)
        #expect(controller.artworkBackgroundCoordinator.lastBackgroundSource == .idle)
        #expect(controller.currentPresentation.currentTrack == nil)
    }

    @Test(arguments: [
        (page: .queue, isRowVisible: false),
        (page: .artwork, isRowVisible: true),
        (page: .lyrics, isRowVisible: false),
    ] as [(page: NowPlayingControlIslandViewModel.ContentSelector, isRowVisible: Bool)])
    func `Now Playing built on a page shows the AirPlay row only with the artwork`(
        page: NowPlayingControlIslandViewModel.ContentSelector,
        isRowVisible: Bool,
    ) {
        let sandbox = TestLibrarySandbox()
        let selection = NowPlayingControlIslandViewModel()
        selection.setContentSelector(page)
        let controller = NowPlayingCompactController(
            environment: sandbox.makeEnvironment(),
            controlIslandViewModel: selection,
        )
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.view.layoutIfNeeded()

        let row = controller.pageViewController.compactTransportView.auxiliaryContainerView
        #expect(controller.pageViewController.pagingSectionView.currentPage == page)
        #expect(row.alpha == (isRowVisible ? 1 : 0))
    }
}

private func makeNowPlayingSnapshot(
    trackID: String,
    title: String,
    artworkURL: URL?,
) -> PlaybackSnapshot {
    let track = PlaybackTrack(
        id: trackID,
        title: title,
        artistName: "Artist",
        albumName: "Album",
        artworkURL: artworkURL,
        durationInSeconds: 180,
    )

    return PlaybackSnapshot(
        state: .playing,
        queue: [track],
        playerIndex: 0,
        currentTime: 0,
        duration: 180,
        repeatMode: .off,
        shuffled: false,
        source: .library,
        isCurrentTrackLiked: false,
        outputDevice: nil,
    )
}

private func makeArtworkFile(
    in directory: URL,
    name: String,
    color: UIColor,
) throws -> URL {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
    let image = renderer.image { context in
        color.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    }
    let data = try #require(image.pngData())
    let fileURL = directory.appendingPathComponent(name, isDirectory: false)
    try data.write(to: fileURL, options: .atomic)
    return fileURL
}
