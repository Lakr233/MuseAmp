//
//  LibraryResolver+AlbumMerge.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SubsonicClientKit

/// The library's part of an album: its rows, in album order.
nonisolated struct LocalAlbumSnapshot: Sendable, Hashable {
    let album: AlbumGroup?
    let tracks: [AudioTrackRecord]
    /// The IDs among `tracks` whose file exists.
    let downloadedIDs: Set<String>
}

/// The catalog cache's copy of an album.
nonisolated struct StoredAlbumSnapshot: Sendable, Hashable {
    let album: CatalogCachedAlbum
    let songs: [String: CatalogCachedSong]

    init(album: CatalogCachedAlbum, songs: [String: CatalogCachedSong]) {
        self.album = album
        self.songs = songs
    }

    init(_ stored: CatalogStoredAlbum) {
        self.init(album: stored.album, songs: stored.songs)
    }
}

/// What the server said about an album in this session.
nonisolated enum ServerAlbumSnapshot: Sendable {
    case answer(CatalogAlbum, CatalogCompleteness)
    /// Subsonic error 70.
    case notFound

    /// The same rule the catalog cache applies (`CatalogListAnswer`): no
    /// songs is header only (`.stub`), fewer songs than the album counts is
    /// partial.
    static func completeness(of album: CatalogAlbum) -> CatalogCompleteness {
        let received = album.relationships?.tracks?.data.count ?? 0
        guard received > 0 else {
            return .stub
        }
        guard let expected = album.attributes.trackCount, expected > 0 else {
            return .complete
        }
        return received >= expected ? .complete : .partial
    }
}

/// Texts that stand for "nothing known" and must not win over a real value.
nonisolated enum LibraryPlaceholders {
    /// Downloads and imports wrote the localized "Unknown Album" when the
    /// server or the file had no album title, in whatever language the app
    /// ran in then.
    static func isUnknownAlbumTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return true
        }
        let folded = trimmed.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        return unknownAlbumTitles.contains(folded)
            || folded == String(localized: "Unknown Album").folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    private static let unknownAlbumTitles: Set<String> = ["unknown album", "未知专辑", "未知專輯"]
}

/// Field and track merging for album pages (DATA 11.3, UI 7.4). Pure, so
/// every rule is tested without I/O. "An empty value never replaces a filled
/// one" holds for every field.
nonisolated enum AlbumMerge {
    static func resolve(
        reference: AlbumReference,
        albumID: String?,
        library: LocalAlbumSnapshot?,
        stored: StoredAlbumSnapshot?,
        server: ServerAlbumSnapshot?,
        availability: CatalogAvailability,
        refresh: CatalogRefreshOutcome?,
    ) -> ResolvedAlbum {
        let localTracks = library?.tracks ?? []
        let storedAlbum = stored?.album
        let storedRecord = storedAlbum?.record

        var serverAlbum: CatalogAlbum?
        var serverCompleteness: CatalogCompleteness?
        var serverSaysNotFound = false
        switch server {
        case let .answer(album, completeness):
            serverAlbum = album
            serverCompleteness = completeness
        case .notFound:
            serverSaysNotFound = true
        case nil:
            break
        }

        let serverState: CatalogEntityState? = if serverSaysNotFound {
            .notFound
        } else if serverAlbum != nil {
            .present
        } else if storedAlbum?.fetchedAt != nil {
            storedAlbum?.state
        } else {
            nil
        }

        // Header. The library wins for albums with local rows, so the page
        // reads like the Albums list; a placeholder title never wins.
        let libraryTitle = localTracks.isEmpty ? nil : (library?.album?.albumTitle ?? localTracks.first?.albumTitle)
        let title = [libraryTitle, serverAlbum?.attributes.name, storedRecord?.title, reference.title]
            .lazy
            .compactMap(\.self)
            .first { !LibraryPlaceholders.isUnknownAlbumTitle($0) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let owners = albumOwners(
            libraryLine: localTracks.isEmpty ? nil : library?.album?.artistName,
            serverAlbum: serverAlbum,
            storedRecord: storedRecord,
            hint: reference.artistName,
        )

        let artwork = (localTracks.isEmpty ? nil : library?.album?.artworkTrackID.map { ArtworkReference.localTrack(trackID: $0) })
            ?? ArtworkReference(artwork: serverAlbum?.attributes.artwork)
            ?? storedRecord?.coverArtID?.nilIfEmpty.map { ArtworkReference.server(coverArtID: $0) }
            ?? reference.artwork

        let releaseYear = localTracks.lazy.compactMap { year(from: $0.releaseDate) }.first
            ?? year(from: serverAlbum?.attributes.releaseDate)
            ?? storedRecord?.year
        let genre = localTracks.lazy.compactMap(\.genreName.nilIfEmpty).first
            ?? serverAlbum?.attributes.genreNames?.first.nilIfEmpty
            ?? storedRecord?.genre.nilIfEmpty
        let serverTrackCount = serverAlbum.flatMap { $0.attributes.trackCount ?? $0.relationships?.tracks?.data.count }
            ?? storedRecord?.songCount

        let tracks = mergeTracks(
            library: library,
            stored: stored,
            serverAlbum: serverAlbum,
            serverCompleteness: serverCompleteness,
            isNotFound: serverState == .notFound,
        )

        var sources: Set<CatalogSource> = []
        if !localTracks.isEmpty {
            sources.insert(.library)
        }
        if stored != nil {
            sources.insert(.stored)
        }
        if server != nil {
            sources.insert(.server)
        }
        if sources.isEmpty {
            sources.insert(.hints)
        }

        return ResolvedAlbum(
            reference: reference,
            albumID: albumID,
            title: title,
            artistLine: owners.line,
            artists: owners.artists,
            isCompilation: owners.isCompilation,
            artwork: artwork,
            year: releaseYear,
            genre: genre,
            tracks: tracks,
            serverTrackCount: serverTrackCount,
            serverState: serverState,
            availability: availability,
            sources: sources,
            refresh: refresh,
        )
    }

    // MARK: Owners

    private static func albumOwners(
        libraryLine: String?,
        serverAlbum: CatalogAlbum?,
        storedRecord: CatalogAlbumRecord?,
        hint: String,
    ) -> (line: String, artists: [ArtistReference], isCompilation: Bool) {
        let serverCredits: [CatalogArtistCreditRecord] = (serverAlbum?.relationships?.artists?.data ?? []).compactMap { artist in
            guard let name = artist.attributes.name.nilIfEmpty else {
                return nil
            }
            return CatalogArtistCreditRecord(id: artist.id.nilIfEmpty, name: name)
        }
        let storedCredits = storedRecord?.artists ?? []

        // Each source with the explicit list that names its owners.
        let candidates: [(line: String?, explicit: [CatalogArtistCreditRecord])] = [
            (libraryLine, []),
            (serverAlbum?.attributes.artistName, serverCredits),
            (storedRecord?.artistName, storedCredits),
            (hint, []),
        ]
        let chosen = candidates.first { candidate in
            guard let line = candidate.line else {
                return false
            }
            return !ArtistIdentity.isUnknownPlaceholder(line)
        }
        guard let chosen, let line = chosen.line?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return ("", [], false)
        }
        let lineKey = ArtistIdentity.key(for: line)
        if ArtistIdentity.kind(forKey: lineKey) == .compilation {
            return (line, [], true)
        }
        let serverIDs = serverIDsByKey(serverCredits + storedCredits)
        let explicitNames = chosen.explicit.isEmpty ? nil : chosen.explicit.map(\.name)
        let artists = ArtistCreditParser.parse(line, explicitNames: explicitNames, knownKeys: [])
            .credits
            .filter { $0.role == .main && !$0.key.isEmpty && ArtistIdentity.kind(forKey: $0.key) == .artist }
            .map { ArtistReference(credit: $0, serverID: serverIDs[$0.key]) }
        return (line, artists, false)
    }

    /// Server artist IDs by identity key; the first ID for a key wins.
    private static func serverIDsByKey(_ credits: [CatalogArtistCreditRecord]) -> [String: String] {
        var result: [String: String] = [:]
        for credit in credits {
            guard let id = credit.id?.nilIfEmpty else {
                continue
            }
            let key = ArtistIdentity.key(for: credit.name)
            if !key.isEmpty, result[key] == nil {
                result[key] = id
            }
        }
        return result
    }

    private static func credits(
        for artistName: String,
        explicit: [CatalogArtistCreditRecord],
        idsFrom idCredits: [CatalogArtistCreditRecord],
    ) -> [ArtistReference] {
        let serverIDs = serverIDsByKey(idCredits)
        let explicitNames = explicit.isEmpty ? nil : explicit.map(\.name)
        return ArtistCreditParser.parse(artistName, explicitNames: explicitNames, knownKeys: [])
            .credits
            .filter { !$0.key.isEmpty }
            .map { ArtistReference(credit: $0, serverID: serverIDs[$0.key]) }
    }

    // MARK: Tracks

    private struct Candidate {
        let songID: String
        let occurrence: Int
        let sourceIndex: Int
        let local: AudioTrackRecord?
        let server: CatalogSong?
        let stored: CatalogCachedSong?
    }

    /// Rows are the library's rows, always, plus the server's other songs:
    /// from this session's answer when it listed songs (a partial answer
    /// keeps stored songs it lacks), else from the stored list. After "not
    /// found", only library rows remain.
    private static func mergeTracks(
        library: LocalAlbumSnapshot?,
        stored: StoredAlbumSnapshot?,
        serverAlbum: CatalogAlbum?,
        serverCompleteness: CatalogCompleteness?,
        isNotFound: Bool,
    ) -> [ResolvedAlbumTrack] {
        let localTracks = library?.tracks ?? []
        let downloadedIDs = library?.downloadedIDs ?? []
        let storedIDs = stored?.album.trackIDs ?? []

        var serverTracks: [CatalogSong] = []
        var remoteIDs: [String] = []
        if !isNotFound {
            switch serverCompleteness {
            case .complete:
                serverTracks = serverAlbum?.relationships?.tracks?.data ?? []
                remoteIDs = serverTracks.map(\.id)
            case .partial:
                serverTracks = serverAlbum?.relationships?.tracks?.data ?? []
                let answered = Set(serverTracks.map(\.id))
                remoteIDs = serverTracks.map(\.id) + storedIDs.filter { !answered.contains($0) }
            case .stub, nil:
                remoteIDs = storedIDs
            }
        }
        // Each occurrence of a song listed twice keeps its own entry (its
        // own number); rows past the answer's occurrences use the first.
        var serverSongs: [String: [CatalogSong]] = [:]
        for song in serverTracks {
            serverSongs[song.id, default: []].append(song)
        }
        func serverSong(_ songID: String, occurrence: Int) -> CatalogSong? {
            guard let songs = serverSongs[songID] else {
                return nil
            }
            return songs.indices.contains(occurrence) ? songs[occurrence] : songs.first
        }

        var localByID: [String: AudioTrackRecord] = [:]
        for track in localTracks where localByID[track.trackID] == nil {
            localByID[track.trackID] = track
        }

        var candidates: [Candidate] = []
        var occurrences: [String: Int] = [:]
        var placedLocalIDs: Set<String> = []
        for songID in remoteIDs where !songID.isEmpty {
            let occurrence = occurrences[songID, default: 0]
            occurrences[songID] = occurrence + 1
            let local = occurrence == 0 ? localByID[songID] : nil
            if local != nil {
                placedLocalIDs.insert(songID)
            }
            candidates.append(Candidate(
                songID: songID,
                occurrence: occurrence,
                sourceIndex: candidates.count,
                local: local,
                server: serverSong(songID, occurrence: occurrence),
                stored: stored?.songs[songID],
            ))
        }
        for track in localTracks where !placedLocalIDs.contains(track.trackID) {
            placedLocalIDs.insert(track.trackID)
            candidates.append(Candidate(
                songID: track.trackID,
                occurrence: 0,
                sourceIndex: candidates.count,
                local: track,
                server: serverSong(track.trackID, occurrence: 0),
                stored: stored?.songs[track.trackID],
            ))
        }

        let merged = candidates.map { candidate in
            (candidate.sourceIndex, mergeTrack(candidate, isDownloaded: candidate.local != nil && downloadedIDs.contains(candidate.songID)))
        }
        // Disc, then number; equal numbers keep server order, then the
        // library's album order.
        return merged.sorted { lhs, rhs in
            let left = (lhs.1.discNumber ?? 1, lhs.1.trackNumber ?? .max, lhs.0)
            let right = (rhs.1.discNumber ?? 1, rhs.1.trackNumber ?? .max, rhs.0)
            return left < right
        }.map(\.1)
    }

    private static func mergeTrack(_ candidate: Candidate, isDownloaded: Bool) -> ResolvedAlbumTrack {
        let serverAttributes = candidate.server?.attributes
        let storedRecord = candidate.stored?.record
        let serverCredits: [CatalogArtistCreditRecord] = (candidate.server?.relationships?.artists?.data ?? []).compactMap { artist in
            guard let name = artist.attributes.name.nilIfEmpty else {
                return nil
            }
            return CatalogArtistCreditRecord(id: artist.id.nilIfEmpty, name: name)
        }
        let storedCredits = storedRecord?.artists ?? []
        let remoteTitle = serverAttributes?.name.nilIfEmpty ?? storedRecord?.title.nilIfEmpty
        let remoteArtist = [serverAttributes?.artistName, storedRecord?.artistName]
            .lazy
            .compactMap(\.self)
            .first { !ArtistIdentity.isUnknownPlaceholder($0) }
        let remoteDisc = serverAttributes?.discNumber ?? storedRecord?.discNumber
        let remoteNumber = serverAttributes?.trackNumber ?? storedRecord?.trackNumber
        let remoteDuration = serverAttributes?.durationInMillis.map { Double($0) / 1000 }
            ?? storedRecord?.durationSeconds.map(Double.init)
        let remoteArtwork = ArtworkReference(artwork: serverAttributes?.artwork)
            ?? storedRecord?.coverArtID?.nilIfEmpty.map { ArtworkReference.server(coverArtID: $0) }
        let catalogSong = candidate.server ?? candidate.stored.map { stored in
            CatalogRecordMapper.catalogSong(stored.record, artworkURL: { _ in nil })
        }
        let isExplicit = serverAttributes?.contentRating == "explicit"

        if let local = candidate.local {
            // Library values win so the row reads as it does in Songs; the
            // server only fills gaps.
            let artistName = ArtistIdentity.isUnknownPlaceholder(local.artistName)
                ? (remoteArtist ?? local.artistName)
                : local.artistName
            return ResolvedAlbumTrack(
                songID: candidate.songID,
                occurrence: candidate.occurrence,
                title: local.title.nilIfEmpty ?? remoteTitle ?? local.title,
                artistName: artistName,
                credits: credits(for: artistName, explicit: [], idsFrom: serverCredits + storedCredits),
                discNumber: local.discNumber ?? remoteDisc,
                trackNumber: local.trackNumber ?? remoteNumber,
                durationSeconds: local.durationSeconds > 0 ? local.durationSeconds : remoteDuration,
                isExplicit: isExplicit,
                isDownloaded: isDownloaded,
                artwork: local.hasEmbeddedArtwork ? .localTrack(trackID: local.trackID) : remoteArtwork,
                localRecord: local,
                catalogSong: catalogSong,
            )
        }

        let artistName = remoteArtist ?? ""
        let explicit = serverCredits.isEmpty ? storedCredits : serverCredits
        return ResolvedAlbumTrack(
            songID: candidate.songID,
            occurrence: candidate.occurrence,
            title: remoteTitle ?? "",
            artistName: artistName,
            credits: credits(for: artistName, explicit: explicit, idsFrom: serverCredits + storedCredits),
            discNumber: remoteDisc,
            trackNumber: remoteNumber,
            durationSeconds: remoteDuration,
            isExplicit: isExplicit,
            isDownloaded: false,
            artwork: remoteArtwork,
            localRecord: nil,
            catalogSong: catalogSong,
        )
    }

    // MARK: Helpers

    /// The year of "2007" or "2007-05-01".
    static func year(from releaseDate: String?) -> Int? {
        guard let releaseDate = releaseDate?.nilIfEmpty, releaseDate.count >= 4,
              let year = Int(releaseDate.prefix(4)), year > 0
        else {
            return nil
        }
        return year
    }
}
