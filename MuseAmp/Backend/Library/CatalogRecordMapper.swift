//
//  CatalogRecordMapper.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// Converts server models into the records the catalog cache stores, and
/// back. Only cover art IDs cross into a record: artwork URLs carry the user
/// name and a token, so going back they are built again at display time.
nonisolated enum CatalogRecordMapper {
    // MARK: Server to record

    static func record(_ album: CatalogAlbum) -> CatalogAlbumRecord {
        let attributes = album.attributes
        let credits = credits(album.relationships?.artists)
        return CatalogAlbumRecord(
            albumID: album.id,
            title: attributes.name,
            artistName: attributes.artistName,
            artistID: credits.first?.id,
            artists: credits,
            coverArtID: attributes.artwork?.coverArtID,
            year: year(attributes.releaseDate),
            genre: attributes.genreNames?.first,
            songCount: attributes.trackCount,
            durationSeconds: nil,
            sortName: attributes.sortName,
        )
    }

    /// The album's songs in server order, each knowing its album.
    static func tracks(of album: CatalogAlbum) -> [CatalogSongRecord] {
        (album.relationships?.tracks?.data ?? []).map { song in
            var record = record(song)
            record.albumID = record.albumID ?? album.id
            record.albumTitle = record.albumTitle ?? album.attributes.name
            return record
        }
    }

    static func record(_ song: CatalogSong) -> CatalogSongRecord {
        let attributes = song.attributes
        let credits = credits(song.relationships?.artists)
        return CatalogSongRecord(
            songID: song.id,
            title: attributes.name,
            artistName: attributes.artistName,
            artistID: credits.first?.id,
            artists: credits,
            albumID: song.relationships?.albums?.data.first?.id,
            albumTitle: attributes.albumName,
            trackNumber: attributes.trackNumber,
            discNumber: attributes.discNumber,
            durationSeconds: attributes.durationInMillis.map { $0 / 1000 },
            year: year(attributes.releaseDate),
            genre: attributes.genreNames?.first,
            coverArtID: attributes.artwork?.coverArtID,
        )
    }

    /// The album a song names, as a stub (search, song answers).
    static func albumStub(of song: CatalogSong) -> CatalogAlbumRecord? {
        guard let album = song.relationships?.albums?.data.first, !album.id.isEmpty else {
            return nil
        }
        var stub = record(album)
        // The song's artist is not necessarily the album's (compilations):
        // only an explicit album artist list may name the owner.
        let owners = credits(song.relationships?.albumArtists)
        stub.artistName = owners.map(\.name).joined(separator: " & ")
        stub.artistID = owners.first?.id
        stub.artists = owners
        return stub
    }

    static func record(_ artist: CatalogArtist) -> CatalogArtistRecord {
        CatalogArtistRecord(
            artistID: artist.id,
            name: artist.attributes.name,
            coverArtID: artist.attributes.artwork?.coverArtID,
            albumCount: artist.attributes.albumCount,
            sortName: artist.attributes.sortName,
        )
    }

    /// The artist's album list from `getArtist`, or nil when the answer
    /// carried none (header only).
    static func albums(of artist: CatalogArtist) -> [CatalogAlbumRecord]? {
        artist.relationships?.albums?.data.map(record)
    }

    // MARK: Record to server

    /// `artworkURL` builds a signed URL from a cover art ID at display time,
    /// usually `APIClient.artworkURL(coverArtID:width:height:)`.
    static func catalogSong(_ record: CatalogSongRecord, artworkURL: (String) -> String?) -> CatalogSong {
        let artwork = artwork(record.coverArtID, artworkURL: artworkURL)
        let album = record.albumID.map { albumID in
            CatalogAlbum(
                id: albumID,
                type: "albums",
                href: nil,
                attributes: CatalogAlbumAttributes(artistName: "", name: record.albumTitle ?? "", artwork: artwork),
                relationships: nil,
            )
        }
        return CatalogSong(
            id: record.songID,
            type: "songs",
            href: nil,
            attributes: CatalogSongAttributes(
                name: record.title,
                artistName: record.artistName,
                albumName: record.albumTitle,
                durationInMillis: record.durationSeconds.map { $0 * 1000 },
                trackNumber: record.trackNumber,
                discNumber: record.discNumber,
                releaseDate: record.year.map(String.init),
                hasLyrics: true,
                artwork: artwork,
                genreNames: record.genre.map { [$0] },
            ),
            relationships: CatalogSongRelationships(
                artists: artistList(record.artists),
                albums: album.map { ResourceList(href: nil, next: nil, data: [$0]) },
            ),
        )
    }

    static func catalogAlbum(
        _ record: CatalogAlbumRecord,
        tracks: [CatalogSongRecord],
        artworkURL: (String) -> String?,
    ) -> CatalogAlbum {
        let songs = tracks.map { catalogSong($0, artworkURL: artworkURL) }
        return CatalogAlbum(
            id: record.albumID,
            type: "albums",
            href: nil,
            attributes: CatalogAlbumAttributes(
                artistName: record.artistName,
                name: record.title,
                trackCount: record.songCount,
                releaseDate: record.year.map(String.init),
                genreNames: record.genre.map { [$0] },
                artwork: artwork(record.coverArtID, artworkURL: artworkURL),
                sortName: record.sortName,
            ),
            relationships: CatalogAlbumRelationships(
                artists: artistList(record.artists),
                tracks: songs.isEmpty ? nil : ResourceList(href: nil, next: nil, data: songs),
            ),
        )
    }

    static func catalogArtist(_ record: CatalogArtistRecord, artworkURL: (String) -> String?) -> CatalogArtist {
        CatalogArtist(
            id: record.artistID,
            attributes: CatalogArtistAttributes(
                name: record.name,
                artwork: artwork(record.coverArtID, artworkURL: artworkURL),
                albumCount: record.albumCount,
                sortName: record.sortName,
            ),
        )
    }

    // MARK: Helpers

    private static func credits(_ list: ResourceList<CatalogArtist>?) -> [CatalogArtistCreditRecord] {
        (list?.data ?? []).compactMap { artist in
            let name = artist.attributes.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                return nil
            }
            return CatalogArtistCreditRecord(id: artist.id.isEmpty ? nil : artist.id, name: name)
        }
    }

    private static func artistList(_ credits: [CatalogArtistCreditRecord]) -> ResourceList<CatalogArtist>? {
        guard !credits.isEmpty else {
            return nil
        }
        let artists = credits.map { CatalogArtist(id: $0.id ?? "", attributes: CatalogArtistAttributes(name: $0.name)) }
        return ResourceList(href: nil, next: nil, data: artists)
    }

    private static func artwork(_ coverArtID: String?, artworkURL: (String) -> String?) -> Artwork? {
        guard let coverArtID, !coverArtID.isEmpty else {
            return nil
        }
        return Artwork(width: nil, height: nil, url: artworkURL(coverArtID), coverArtID: coverArtID)
    }

    /// The year from `releaseDate` ("2007" or "2007-05-01").
    private static func year(_ releaseDate: String?) -> Int? {
        guard let releaseDate, releaseDate.count >= 4, let year = Int(releaseDate.prefix(4)), year > 0 else {
            return nil
        }
        return year
    }
}
