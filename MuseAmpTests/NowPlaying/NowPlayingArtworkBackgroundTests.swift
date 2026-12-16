import ColorfulX
import ColorVector
import Foundation
@testable import MuseAmp
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct NowPlayingArtworkBackgroundTests {
    @Test
    func `a rebuilt Now Playing starts with the palette already in place`() async throws {
        let sandbox = TestLibrarySandbox()
        let artworkURL = sandbox.baseDirectory.appendingPathComponent("palette-\(UUID().uuidString).png")
        try #require(makeImage().pngData()).write(to: artworkURL)
        func makeBackground() -> (NowPlayingArtworkBackgroundView, NowPlayingArtworkBackgroundCoordinator) {
            let view = NowPlayingArtworkBackgroundView()
            let coordinator = NowPlayingArtworkBackgroundCoordinator(
                backgroundView: view,
                logOwner: "NowPlayingArtworkBackgroundTests",
                currentArtworkURL: { artworkURL },
            )
            coordinator.applyIdleBackground()
            return (view, coordinator)
        }
        func colors(of view: NowPlayingArtworkBackgroundView) -> [SIMD4<Double>] {
            view.gradientView.speckles.filter(\.enabled).map(\.color.v)
        }

        let (firstView, firstCoordinator) = makeBackground()
        let idleColors = colors(of: firstView)
        firstCoordinator.update(using: .artwork(url: artworkURL))
        try await waitUntil(timeout: 15, colors(of: firstView) != idleColors)

        let (rebuiltView, rebuiltCoordinator) = makeBackground()
        #expect(colors(of: rebuiltView) == idleColors)
        rebuiltCoordinator.update(using: .artwork(url: artworkURL))

        #expect(colors(of: rebuiltView) == colors(of: firstView))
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
