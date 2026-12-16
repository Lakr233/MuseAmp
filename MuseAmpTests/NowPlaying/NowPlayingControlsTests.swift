@testable import MuseAmp
import MuseAmpPlayerKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct NowPlayingControlsTests {
    @Test
    func `Next is unavailable on the last song unless the queue repeats`() async throws {
        let harness = try await PlaybackHarness.playing(trackCount: 2)
        harness.controller.setRepeatMode(.off)
        let button = NextPlayerControlButton(playbackController: harness.controller)
        try await waitUntil(button.isEnabled && button.alpha == 1)

        harness.controller.next()
        try await waitUntil(!button.isEnabled)
        #expect(harness.controller.snapshot.currentTrack?.id == "track-1")

        harness.controller.setRepeatMode(.queue)
        try await waitUntil(button.isEnabled)
    }

    @Test
    func `Play is unavailable until there is a track`() async throws {
        let harness = try PlaybackHarness()
        harness.controller.setUIPublishingSuspended(false)
        let button = PlayPausePlayerControlButton(playbackController: harness.controller)
        try await waitUntil(!button.isEnabled)

        let tracks = try makeSilentTracks(count: 1, in: harness.sandbox)
        _ = await harness.controller.play(tracks: tracks, source: .library)
        try await waitUntil(button.isEnabled)

        harness.controller.stop()
        try await waitUntil(!button.isEnabled)
    }

    @Test
    func `an unavailable control is dimmed but still visible`() throws {
        let button = try NextPlayerControlButton(playbackController: PlaybackHarness().controller)
        button.setAvailable(true)
        #expect(brightness(of: button) > 0.9)

        button.setAvailable(false)
        let dimmed = brightness(of: button)
        #expect(dimmed > 0.2)
        #expect(dimmed < 0.5)
    }

    /// Brightest pixel, from 0 to 1, of the button drawn on black.
    private func brightness(of button: UIButton) -> Double {
        let canvas = UIView(frame: CGRect(x: 0, y: 0, width: 60, height: 44))
        canvas.backgroundColor = .black
        button.frame = canvas.bounds
        canvas.addSubview(button)
        canvas.layoutIfNeeded()
        button.updateConfiguration()
        button.layoutIfNeeded()

        var pixels = [UInt8](repeating: 0, count: 60 * 44)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress,
                width: 60,
                height: 44,
                bitsPerComponent: 8,
                bytesPerRow: 60,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue,
            )
            if let context {
                canvas.layer.render(in: context)
            }
        }
        return Double(pixels.max() ?? 0) / 255
    }
}
