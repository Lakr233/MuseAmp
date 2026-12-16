//
//  AlbumPagePresentationTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

struct AlbumPagePresentationTests {
    // MARK: Buttons (UI 7.2)

    @Test
    func `buttons follow how much of the album is downloaded`() {
        let songs = ["a", "b", "c", "d"]
        #expect(AlbumPagePresentation.headerActions(songIDs: songs, downloaded: Set(songs), activeDownloads: []) == [
            .play(isEnabled: true), .shuffle(isEnabled: true),
        ])
        #expect(AlbumPagePresentation.headerActions(songIDs: songs, downloaded: ["a"], activeDownloads: []) == [
            .play(isEnabled: true), .shuffle(isEnabled: true), .downloadMore(count: 3),
        ])
        #expect(AlbumPagePresentation.headerActions(songIDs: songs, downloaded: [], activeDownloads: []) == [.download])
        #expect(AlbumPagePresentation.headerActions(songIDs: songs, downloaded: ["a"], activeDownloads: ["b", "c"]) == [
            .play(isEnabled: true), .shuffle(isEnabled: true), .downloading(downloaded: 1, total: 4),
        ])
        #expect(AlbumPagePresentation.headerActions(songIDs: songs, downloaded: [], activeDownloads: ["b"]) == [
            .downloading(downloaded: 0, total: 4),
        ])
    }

    @Test
    func `a song listed twice counts once and an empty page keeps disabled buttons`() {
        #expect(AlbumPagePresentation.headerActions(songIDs: ["a", "a", "b"], downloaded: ["a"], activeDownloads: []) == [
            .play(isEnabled: true), .shuffle(isEnabled: true), .downloadMore(count: 1),
        ])
        #expect(AlbumPagePresentation.headerActions(songIDs: [], downloaded: [], activeDownloads: []) == [
            .play(isEnabled: false), .shuffle(isEnabled: false),
        ])
        // A finished download that still has a task counts as downloaded.
        #expect(AlbumPagePresentation.headerActions(songIDs: ["a"], downloaded: ["a"], activeDownloads: ["a"]) == [
            .play(isEnabled: true), .shuffle(isEnabled: true),
        ])
    }

    // MARK: Row marks (UI 7.3)

    @Test
    func `rows carry a mark unless downloaded`() {
        let mark = { (downloaded: Bool, state: ActiveDownloadTask.State?, availability: CatalogAvailability) in
            AlbumPagePresentation.mark(isDownloaded: downloaded, downloadState: state, progress: 0.4, availability: availability)
        }
        #expect(mark(true, nil, .offline) == AlbumTrackMark.none)
        #expect(mark(true, .downloading, .available) == AlbumTrackMark.none)
        #expect(mark(false, nil, .available) == .notDownloaded(isDimmed: false))
        #expect(mark(false, nil, .unknown) == .notDownloaded(isDimmed: false))
        #expect(mark(false, nil, .offline) == .notDownloaded(isDimmed: true))
        #expect(mark(false, nil, .unreachable) == .notDownloaded(isDimmed: true))
        #expect(mark(false, nil, .notConfigured) == .notDownloaded(isDimmed: true))
        #expect(mark(false, .waiting, .available) == .downloading(progress: nil))
        #expect(mark(false, .waitingForNetwork, .offline) == .downloading(progress: nil))
        #expect(mark(false, .paused, .available) == .downloading(progress: nil))
        #expect(mark(false, .downloading, .available) == .downloading(progress: 0.4))
        #expect(mark(false, .failed, .available) == .failed)
    }

    @Test
    func `progress stays between zero and one`() {
        #expect(AlbumPagePresentation.mark(isDownloaded: false, downloadState: .downloading, progress: 1.7, availability: .available)
            == .downloading(progress: 1))
        #expect(AlbumPagePresentation.mark(isDownloaded: false, downloadState: .finalizing, progress: -1, availability: .available)
            == .downloading(progress: 0))
    }

    // MARK: Artist line (UI 7.1)

    @Test
    func `a row names its artist only when it differs from the album artist`() {
        let album = makeAlbum(artistLine: "周杰伦", tracks: [])
        #expect(!AlbumPagePresentation.showsArtist(of: makeRow("a", artist: "周杰伦"), in: album))
        // Same artist in another script or width is the same artist.
        #expect(!AlbumPagePresentation.showsArtist(of: makeRow("a", artist: "周杰倫"), in: album))
        #expect(AlbumPagePresentation.showsArtist(of: makeRow("b", artist: "周杰伦 feat. 费玉清"), in: album))
        #expect(!AlbumPagePresentation.showsArtist(of: makeRow("c", artist: ""), in: album))

        var compilation = makeAlbum(artistLine: "Various Artists", tracks: [])
        compilation.isCompilation = true
        #expect(AlbumPagePresentation.showsArtist(of: makeRow("a", artist: "Adele"), in: compilation))
    }

    // MARK: Discs

    @Test
    func `discs get headings only when there are two or more`() {
        let single = [makeRow("a", disc: 1), makeRow("b", disc: nil)]
        #expect(AlbumPagePresentation.discs(of: single) == [AlbumDisc(number: nil, rows: single)])
        #expect(AlbumPagePresentation.discs(of: []).isEmpty)

        let one = makeRow("a", disc: 1)
        let two = makeRow("b", disc: 2)
        let unnumbered = makeRow("c", disc: nil)
        #expect(AlbumPagePresentation.discs(of: [one, unnumbered, two]) == [
            AlbumDisc(number: 1, rows: [one, unnumbered]),
            AlbumDisc(number: 2, rows: [two]),
        ])
    }

    // MARK: Reconfiguring rows

    @Test
    func `losing the server reconfigures every row, so songs not downloaded dim at once`() {
        let rows = [makeRow("a"), makeRow("b")]
        let reconfigure = { (before: CatalogAvailability?, after: CatalogAvailability, downloads: Set<String>) in
            AlbumPagePresentation.rowsToReconfigure(
                previous: rows,
                current: rows,
                previousAvailability: before,
                availability: after,
                changedSongIDs: downloads,
            )
        }
        // A failed refresh leaves the rows equal but the server unreachable.
        #expect(reconfigure(.available, .unreachable, []) == rows.map(\.id))
        #expect(reconfigure(.unreachable, .available, []) == rows.map(\.id))
        #expect(reconfigure(.unknown, .offline, []) == rows.map(\.id))
        // Same reachability, nothing changed: nothing to do.
        #expect(reconfigure(.offline, .unreachable, []).isEmpty)
        #expect(reconfigure(nil, .offline, []).isEmpty)
        // A download that changed with the update reconfigures its row.
        #expect(reconfigure(.available, .available, ["b"]) == [rows[1].id])
    }

    @Test
    func `changed rows are reconfigured and new rows are left to the insert`() {
        let before = [makeRow("a", seconds: 100), makeRow("b")]
        let after = [makeRow("a", seconds: 120), makeRow("b"), makeRow("c")]
        #expect(AlbumPagePresentation.rowsToReconfigure(
            previous: before,
            current: after,
            previousAvailability: .available,
            availability: .available,
            changedSongIDs: [],
        ) == [after[0].id])
    }

    // MARK: Header and footer lines

    @Test
    func `the header line reads year, songs and minutes of the rows shown`() {
        let rows = [makeRow("a", seconds: 120), makeRow("b", seconds: 150)]
        #expect(AlbumPagePresentation.headerDetail(year: 2003, rows: rows)
            == [String(2003), LibrarySummaryText.songsAndDuration(count: 2, seconds: 270)].joinedForDisplay)
        #expect(AlbumPagePresentation.headerDetail(year: nil, rows: rows) == LibrarySummaryText.songsAndDuration(count: 2, seconds: 270))
        #expect(AlbumPagePresentation.headerDetail(year: 2003, rows: []) == "2003")
        #expect(AlbumPagePresentation.footerSummary(rows: rows) == LibrarySummaryText.songsAndDuration(count: 2, seconds: 270))
        #expect(AlbumPagePresentation.footerSummary(rows: []) == nil)
    }

    // MARK: Helpers

    private func makeRow(_ songID: String, artist: String = "", disc: Int? = 1, seconds: Double? = 200) -> ResolvedAlbumTrack {
        ResolvedAlbumTrack(
            songID: songID,
            occurrence: 0,
            title: songID,
            artistName: artist,
            credits: [],
            discNumber: disc,
            trackNumber: nil,
            durationSeconds: seconds,
            isExplicit: false,
            isDownloaded: false,
            artwork: nil,
            localRecord: nil,
            catalogSong: nil,
        )
    }

    private func makeAlbum(artistLine: String, tracks: [ResolvedAlbumTrack]) -> ResolvedAlbum {
        ResolvedAlbum(
            reference: AlbumReference(albumID: "al-1"),
            albumID: "al-1",
            title: "Album",
            artistLine: artistLine,
            artists: [],
            isCompilation: false,
            artwork: nil,
            year: nil,
            genre: nil,
            tracks: tracks,
            serverTrackCount: nil,
            serverState: nil,
            availability: .available,
            sources: [.library],
            refresh: nil,
        )
    }
}
