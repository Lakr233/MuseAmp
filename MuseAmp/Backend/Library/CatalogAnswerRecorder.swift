//
//  CatalogAnswerRecorder.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// Why a server request gave nothing to store.
nonisolated enum CatalogAnswerFailure: Hashable, Sendable {
    /// The request never got an answer: offline, timeout, host not found.
    case transport
    /// The server answered with an error: any HTTP status (404 included),
    /// a Subsonic error other than 70, authentication.
    case server
    /// The answer could not be read, or carried no object.
    case invalidAnswer
    case cancelled
}

/// What recording one server attempt did.
nonisolated enum CatalogAnswerOutcome: Hashable, Sendable {
    /// A usable answer reached the cache.
    case stored(CatalogWriteResult)
    /// Subsonic error 70 for this ID; recorded as not found.
    case notFound(CatalogWriteResult)
    /// Nothing was written; stored data stays as it was.
    case failed(CatalogAnswerFailure)
}

/// The one place that turns a server attempt into cache writes (DATA 10.7):
/// a usable answer is stored, error 70 marks the item not found, and every
/// failure, empty answer or malformed answer writes nothing. Callers keep
/// their own request sharing and pass `requestedAt` from before the
/// request, so a slow answer never overwrites a newer one, and an answer
/// that arrives after sign-out never stores that account's data again.
nonisolated enum CatalogAnswerRecorder {
    /// Nil when the error means "not found" (Subsonic error 70).
    static func failure(for error: Error) -> CatalogAnswerFailure? {
        if error is CancellationError {
            return .cancelled
        }
        guard let apiError = error as? APIError else {
            return (error as? URLError)?.code == .cancelled ? .cancelled : .transport
        }
        if apiError.isNotFound {
            return nil
        }
        switch apiError {
        case .transportFailed:
            return .transport
        case .decodingFailed, .invalidResponse:
            return .invalidAnswer
        case .requestFailed, .subsonicRequestFailed, .invalidRequest:
            return .server
        }
    }

    static func recordAlbum(
        _ result: Result<CatalogAlbum?, Error>,
        albumID: String,
        server: CatalogServerKey,
        requestedAt: Date,
        in cache: CatalogMetadataCache,
    ) async -> CatalogAnswerOutcome {
        switch result {
        case let .success(album?) where album.id == albumID:
            let write = await cache.storeAlbum(
                CatalogRecordMapper.record(album),
                tracks: CatalogRecordMapper.tracks(of: album),
                server: server,
                requestedAt: requestedAt,
            )
            return .stored(write)
        case .success:
            return .failed(.invalidAnswer)
        case let .failure(error):
            guard let failure = failure(for: error) else {
                return await .notFound(cache.markNotFound(album: albumID, server: server, requestedAt: requestedAt))
            }
            return .failed(failure)
        }
    }

    static func recordSong(
        _ result: Result<CatalogSong?, Error>,
        songID: String,
        server: CatalogServerKey,
        requestedAt: Date,
        in cache: CatalogMetadataCache,
    ) async -> CatalogAnswerOutcome {
        switch result {
        case let .success(song?) where song.id == songID:
            if let album = CatalogRecordMapper.albumStub(of: song) {
                await cache.storeAlbumStubs([album], server: server, requestedAt: requestedAt)
            }
            return await .stored(cache.storeSongs([CatalogRecordMapper.record(song)], server: server, requestedAt: requestedAt))
        case .success:
            return .failed(.invalidAnswer)
        case let .failure(error):
            guard let failure = failure(for: error) else {
                return await .notFound(cache.markNotFound(song: songID, server: server, requestedAt: requestedAt))
            }
            return .failed(failure)
        }
    }

    static func recordArtist(
        _ result: Result<CatalogArtist?, Error>,
        artistID: String,
        server: CatalogServerKey,
        requestedAt: Date,
        in cache: CatalogMetadataCache,
    ) async -> CatalogAnswerOutcome {
        switch result {
        case let .success(artist?) where artist.id == artistID:
            let write = await cache.storeArtist(
                CatalogRecordMapper.record(artist),
                albums: CatalogRecordMapper.albums(of: artist),
                server: server,
                requestedAt: requestedAt,
            )
            return .stored(write)
        case .success:
            return .failed(.invalidAnswer)
        case let .failure(error):
            guard let failure = failure(for: error) else {
                return await .notFound(cache.markNotFound(artist: artistID, server: server, requestedAt: requestedAt))
            }
            return .failed(failure)
        }
    }

    /// Search results and other answers that name items without being the
    /// item's own answer: stored as stubs, which only fill empty fields.
    /// `requestedAt` is when the request started, as for the other answers.
    static func recordStubs(
        songs: [CatalogSong] = [],
        albums: [CatalogAlbum] = [],
        artists: [CatalogArtist] = [],
        server: CatalogServerKey,
        requestedAt: Date,
        in cache: CatalogMetadataCache,
    ) async {
        let albumStubs = albums.map(CatalogRecordMapper.record) + songs.compactMap(CatalogRecordMapper.albumStub)
        if !albumStubs.isEmpty {
            await cache.storeAlbumStubs(albumStubs, server: server, requestedAt: requestedAt)
        }
        if !songs.isEmpty {
            await cache.storeSongStubs(songs.map(CatalogRecordMapper.record), server: server, requestedAt: requestedAt)
        }
        if !artists.isEmpty {
            await cache.storeArtistStubs(artists.map(CatalogRecordMapper.record), server: server, requestedAt: requestedAt)
        }
    }
}
