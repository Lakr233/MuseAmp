//
//  ArtistMergeTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// The artist page's merge (DATA 11.3, UI 4), without I/O.
struct ArtistMergeTests {
    private let reference = ArtistReference(name: "周杰伦")

    private func libraryPage(
        own: [AlbumGroup] = [],
        appearsOn: [AlbumGroup] = [],
        songs: [LibrarySongRow] = [],
        artworkTrackID: String? = nil,
    ) -> LibraryArtistPage {
        LibraryArtistPage(
            artist: LibraryArtist(
                key: reference.key,
                name: "周杰伦",
                kind: .artist,
                isListed: true,
                albumCount: own.count,
                appearsOnCount: appearsOn.count,
                songCount: songs.count,
                guestSongCount: 0,
                artworkTrackID: artworkTrackID,
                latestAddedAt: nil,
            ),
            ownAlbums: own,
            appearsOn: appearsOn,
            songs: songs,
            credits: [:],
            generation: 1,
        )
    }

    private func album(_ id: String, _ title: String, artist: String = "周杰伦", year: Int? = nil, added: Date? = nil) -> AlbumGroup {
        AlbumGroup(
            albumID: id,
            albumTitle: title,
            artistName: artist,
            trackCount: 10,
            artworkTrackID: "\(id)-t1",
            totalDurationSeconds: 2400,
            year: year,
            latestAddedAt: added,
        )
    }

    private func record(_ id: String, _ title: String, artist: String = "周杰伦", year: Int? = nil, cover: String? = nil) -> CatalogAlbumRecord {
        CatalogAlbumRecord(albumID: id, title: title, artistName: artist, coverArtID: cover, year: year, songCount: 11)
    }

    private func resolve(
        library: LibraryArtistPage?,
        server: [ArtistServerEntry] = [],
        stubs: [CatalogAlbumRecord] = [],
    ) -> ResolvedArtist {
        ArtistMerge.resolve(
            reference: reference,
            library: library,
            server: server,
            stubAlbums: stubs,
            availability: .available,
            refresh: nil,
        )
    }

    @Test
    func `library and server albums merge by ID, newest first, unknown year last`() {
        let library = libraryPage(own: [
            album("al-ye", "叶惠美", year: 2003),
            album("al-unknown", "Demo"),
        ])
        let entry = ArtistServerEntry(
            artistID: "ar-1",
            name: "周杰伦",
            albums: [
                record("al-ye", "叶惠美", year: 2003, cover: "cover-ye"),
                record("al-qi", "七里香", year: 2004),
                record("al-new", "最伟大的作品", year: 2022),
            ],
            isComplete: true,
        )
        let artist = resolve(library: library, server: [entry])
        #expect(artist.ownAlbums.map(\.id) == ["al-new", "al-qi", "al-ye", "al-unknown"])
        let ye = artist.ownAlbums.first { $0.id == "al-ye" }
        #expect(ye?.downloadedTrackCount == 10, "the library's copy is kept")
        #expect(ye?.artwork == .localTrack(trackID: "al-ye-t1"), "a local cover is never replaced")
        #expect(artist.ownAlbums.first { $0.id == "al-qi" }?.isServerOnly == true)
    }

    @Test
    func `a server album under another ID with a library album's title is not shown twice`() {
        let library = libraryPage(own: [album("local-1", "叶惠美", year: 2003)])
        let entry = ArtistServerEntry(
            artistID: "ar-1",
            name: "周杰伦",
            albums: [record("server-9", "葉惠美", year: 2003)],
            isComplete: true,
        )
        #expect(resolve(library: library, server: [entry]).ownAlbums.map(\.id) == ["local-1"])
    }

    @Test
    func `an album the artist appears on is not repeated as its own`() {
        let library = libraryPage(appearsOn: [album("al-ost", "Film Soundtrack", artist: "Various Artists")])
        let entry = ArtistServerEntry(
            artistID: "ar-1",
            name: "周杰伦",
            albums: [record("al-ost", "Film Soundtrack", artist: "Various Artists")],
            isComplete: true,
        )
        let artist = resolve(library: library, server: [entry])
        #expect(artist.ownAlbums.isEmpty)
        #expect(artist.appearsOn.map(\.id) == ["al-ost"])
    }

    @Test
    func `without a full answer, stored stubs give the artist albums offline`() {
        let stub = ArtistServerEntry(artistID: "ar-1", name: "周杰伦")
        let artist = resolve(library: nil, server: [stub], stubs: [record("al-qi", "七里香", year: 2004)])
        #expect(artist.ownAlbums.map(\.id) == ["al-qi"])
        #expect(artist.hasContent)
        #expect(!artist.isPlayable, "nothing is downloaded")
    }

    @Test
    func `stubs are ignored once a complete list is known`() {
        let complete = ArtistServerEntry(
            artistID: "ar-1",
            name: "周杰伦",
            albums: [record("al-new", "最伟大的作品", year: 2022)],
            isComplete: true,
        )
        let artist = resolve(library: nil, server: [complete], stubs: [record("al-gone", "Removed")])
        #expect(artist.ownAlbums.map(\.id) == ["al-new"])
    }

    @Test
    func `the library cover comes first, then the server's`() {
        let entry = ArtistServerEntry(artistID: "ar-1", name: "周杰伦", coverArtID: "ar-cover")
        #expect(resolve(library: libraryPage(artworkTrackID: "t-9"), server: [entry]).artwork == .localTrack(trackID: "t-9"))
        #expect(resolve(library: nil, server: [entry]).artwork == .server(coverArtID: "ar-cover"))
    }

    @Test
    func `not found only when every server ID is gone`() {
        let gone = ArtistServerEntry.notFound(artistID: "ar-1", name: "周杰伦", requestedAt: Date())
        let present = ArtistServerEntry(artistID: "ar-2", name: "周杰伦")
        #expect(resolve(library: nil, server: [gone]).serverState == .notFound)
        #expect(resolve(library: nil, server: [gone, present]).serverState == .present)
        #expect(resolve(library: nil).serverState == nil)
    }

    @Test
    func `the library spelling wins over the opener's`() {
        let opened = ArtistMerge.resolve(
            reference: ArtistReference(name: "周杰倫"),
            library: libraryPage(),
            server: [],
            availability: .available,
            refresh: nil,
        )
        #expect(opened.displayName == "周杰伦")
    }
}
