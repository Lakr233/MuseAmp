import Foundation
@testable import MuseAmp
import MuseAmpPlayerKit
import Testing

@Suite(.serialized)
struct NowPlayingContentMapperTests {
    @Test
    func `Mapper respects clean title preference explicitly`() {
        TrackTitleSanitizer.refresh(titles: ["Song - Live", "Other - Live"])
        let snapshot = PlaybackSnapshot(
            state: .paused,
            queue: [
                PlaybackTrack(
                    id: "track-1",
                    title: "Song - Live",
                    artistName: "Artist",
                    albumName: "Album",
                    albumID: "album-1",
                    durationInSeconds: 180,
                ),
            ],
            playerIndex: 0,
            currentTime: 30,
            duration: 180,
            repeatMode: .off,
            shuffled: false,
            source: nil,
            isCurrentTrackLiked: false,
            outputDevice: nil,
        )

        let cleaned = NowPlayingContentMapper.displayText(
            for: snapshot,
            cleanTitleEnabled: true,
        )
        let raw = NowPlayingContentMapper.displayText(
            for: snapshot,
            cleanTitleEnabled: false,
        )

        #expect(cleaned.title == "Song")
        #expect(cleaned.subtitle == "Artist")
        #expect(raw.title == "Song - Live")
    }

    @Test
    func `Mapper returns placeholder text for empty snapshot`() {
        let display = NowPlayingContentMapper.displayText(
            for: .empty,
            cleanTitleEnabled: true,
        )

        #expect(display.title == String(localized: "Nothing Playing"))
        #expect(display.subtitle == String(localized: "Pick a song to get started"))
    }

    @Test
    func `Mapper returns output device name or default route name`() {
        let device = PlaybackOutputDevice(name: "AirPods Pro", kind: .bluetooth)
        #expect(NowPlayingContentMapper.routeName(for: device) == "AirPods Pro")
        #expect(NowPlayingContentMapper.routeName(for: nil) == String(localized: "iPhone"))
    }
}
