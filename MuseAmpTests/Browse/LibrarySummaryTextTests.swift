import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

@MainActor
struct LibrarySummaryTextTests {
    @Test
    func `durations round to the nearest minute`() {
        #expect(LibrarySummaryText.duration(seconds: 0) == nil)
        #expect(LibrarySummaryText.duration(seconds: 4) == String(localized: "\(1) min"))
        #expect(LibrarySummaryText.duration(seconds: 89) == String(localized: "\(1) min"))
        #expect(LibrarySummaryText.duration(seconds: 90) == String(localized: "\(2) min"))
        #expect(LibrarySummaryText.duration(seconds: 3599) == String(localized: "\(1) hr"))
        #expect(LibrarySummaryText.duration(seconds: 3600 + 110) == String(localized: "\(1) hr \(2) min"))
    }

    @Test
    func `one song is not counted in the plural`() {
        #expect(LibrarySummaryText.songCount(1) == String(localized: "1 song"))
        #expect(LibrarySummaryText.songCount(2) == String(localized: "\(2) songs"))
    }

    @Test
    func `an album and a playlist of the same songs read the same`() {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        // 5 minutes 40 seconds: truncated it is 5 minutes, rounded 6.
        let entries = (0 ..< 2).map { index in
            PlaylistEntry(trackID: "summary-\(index)", title: "Song", artistName: "Artist", durationMillis: 170_000)
        }
        let playlist = environment.playlistStore.importPlaylist(name: "Summary", entries: entries)
        let album = AlbumGroup(
            albumID: "album",
            albumTitle: "Album",
            artistName: "Artist",
            trackCount: 2,
            totalDurationSeconds: 340,
        )

        let albumSubtitle = SongLibraryViewController(environment: environment).albumSubtitle(for: album)
        let playlistSubtitle = PlaylistViewController(environment: environment).playlistSubtitle(for: playlist)

        #expect(albumSubtitle == playlistSubtitle)
        #expect(albumSubtitle.contains(String(localized: "\(6) min")))
    }
}
