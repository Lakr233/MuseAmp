//
//  BrowseDerivation.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Memo and known credit set for one write batch. Not shared between
/// threads; create one per transaction.
struct BrowseDerivationContext {
    private struct ParseInput: Hashable {
        let text: String
        let explicitNames: [String]?
    }

    let knownKeys: Set<String>
    private var memo = TextKeyMemo()
    private var parses: [ParseInput: ArtistCreditParse] = [:]

    init(knownKeys: Set<String>) {
        self.knownKeys = knownKeys
    }

    mutating func parse(_ text: String, explicitNames: [String]?) -> ArtistCreditParse {
        let input = ParseInput(text: text, explicitNames: explicitNames)
        if let cached = parses[input] {
            return cached
        }
        let result = ArtistCreditParser.parse(text, explicitNames: explicitNames, knownKeys: knownKeys)
        parses[input] = result
        return result
    }

    mutating func identityKey(for name: String) -> String {
        memo.identityKey(for: name)
    }

    mutating func indexKey(_ text: String, kind: LibraryIndexKey.Kind) -> (letter: String, sortKey: String) {
        let key = memo.indexKey(text, kind: kind)
        return (key.letter, key.sortKey)
    }

    /// Letter and sort key of an artist name. Compilation labels and the
    /// unknown artist sort under "#", after every other name there, the
    /// unknown artist last: sorting by the localized "Various Artists" text
    /// would make the order depend on the device language.
    mutating func artistIndexKey(_ name: String) -> (letter: String, sortKey: String) {
        let key = identityKey(for: name)
        switch ArtistIdentity.kind(forKey: key) {
        case .unknown:
            return (BrowseDerivation.otherLetter, BrowseDerivation.unknownArtistSortKey)
        case .compilation:
            return (BrowseDerivation.otherLetter, BrowseDerivation.compilationSortKey(identityKey: key))
        case .artist:
            return indexKey(name, kind: .artist)
        }
    }
}

/// Pure functions that compute the derived rows of the browse index.
enum BrowseDerivation {
    static let otherLetter = "#"
    /// "~" ranks "#" last; a reading of "~" or "~~" sorts after every real
    /// reading, which holds only [a-z0-9].
    static let unknownArtistSortKey = "~\u{1}~~\u{1}"

    static func compilationSortKey(identityKey: String) -> String {
        "~\u{1}~\u{1}" + identityKey
    }

    static let ambiguousTrackCreditFlag = 1
    static let ambiguousAlbumCreditFlag = 2

    // MARK: - Tracks

    struct TrackValues: Equatable {
        var keys: TrackKeysRow
        var credits: [TrackArtistRow]
    }

    /// The derived values of one track.
    static func trackValues(
        _ track: TrackRow,
        source: TrackSourceCreditsRow?,
        artworkCached: Bool,
        context: inout BrowseDerivationContext,
    ) -> TrackValues {
        let title = context.indexKey(track.title, kind: .title)
        let artist = context.artistIndexKey(track.artistName)
        let album = context.indexKey(track.albumTitle, kind: .album)
        let parse = context.parse(track.artistName, explicitNames: source?.artistNames)
        let albumParse = context.parse(track.albumArtistName ?? "", explicitNames: source?.albumArtistNames)
        var flags = 0
        if parse.isAmbiguous {
            flags |= ambiguousTrackCreditFlag
        }
        if albumParse.isAmbiguous {
            flags |= ambiguousAlbumCreditFlag
        }
        let keys = TrackKeysRow(
            trackID: track.trackID,
            titleSortKey: title.sortKey,
            titleSection: title.letter,
            artistSortKey: artist.sortKey,
            artistSection: artist.letter,
            albumSortKey: album.sortKey,
            albumSection: album.letter,
            creditKey: parse.wholeKey,
            albumCreditKey: albumParse.wholeKey,
            creditFlags: flags,
            year: year(fromReleaseDate: track.releaseDate),
            artworkCached: artworkCached,
            keysVersion: DatabaseFormat.browseIndexVersion,
        )
        let credits = parse.credits.map { credit in
            TrackArtistRow(
                trackID: track.trackID,
                role: credit.role.rawValue,
                position: credit.position,
                artistKey: credit.key,
                displayName: credit.name,
            )
        }
        return TrackValues(keys: keys, credits: credits)
    }

    /// The first four digits of a release date, when they form a year from
    /// 1000 to 2999.
    static func year(fromReleaseDate releaseDate: String?) -> Int? {
        guard let releaseDate else {
            return nil
        }
        let digits = releaseDate.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4)
        guard digits.count == 4, digits.allSatisfy(\.isASCII), let value = Int(digits), (1000 ... 2999).contains(value) else {
            return nil
        }
        return value
    }

    /// The whole credits of one track: the keys that feed the known set.
    static func knownKeys(artistName: String, albumArtistName: String?, context: inout BrowseDerivationContext) -> [String] {
        [
            context.parse(artistName, explicitNames: nil).wholeKey,
            context.parse(albumArtistName ?? "", explicitNames: nil).wholeKey,
        ].filter { !$0.isEmpty }
    }

    // MARK: - Albums

    struct AlbumTrack {
        let record: AudioTrackRecord
        let keys: TrackKeysRow?
        let source: TrackSourceCreditsRow?
    }

    struct AlbumValues: Equatable {
        var album: AlbumRow
        var owners: [AlbumArtistRow]
    }

    /// The album row and owners of one album, or nil when it has no track.
    static func albumValues(
        albumID: String,
        tracks unordered: [AlbumTrack],
        context: inout BrowseDerivationContext,
    ) -> AlbumValues? {
        guard !unordered.isEmpty else {
            return nil
        }
        let tracks = unordered.sorted { AudioTrackRecord.isInAlbumOrder($0.record, $1.record) }
        let records = tracks.map(\.record)

        let title = mostCommon(records.map(\.albumTitle).filter { !$0.isEmpty }) ?? records[0].albumTitle
        let titleKey = context.indexKey(title, kind: .album)
        let credit = albumCredit(tracks: tracks)

        var kind: ArtistKind
        var owners: [AlbumArtistRow] = []
        var artistSort: (letter: String, sortKey: String)
        switch credit {
        case .none:
            kind = .unknown
            artistSort = (otherLetter, unknownArtistSortKey)
        case .mixed:
            kind = .compilation
            artistSort = (otherLetter, compilationSortKey(identityKey: ""))
        case let .named(text, explicitNames):
            let key = context.identityKey(for: text)
            kind = ArtistIdentity.kind(forKey: key)
            artistSort = context.artistIndexKey(text)
            if kind == .artist {
                let parse = context.parse(text, explicitNames: explicitNames)
                var position = 0
                for item in parse.credits where item.role != .guest && !item.key.isEmpty {
                    owners.append(AlbumArtistRow(
                        albumID: albumID,
                        role: item.role.rawValue,
                        position: position,
                        artistKey: item.key,
                        displayName: item.name,
                    ))
                    position += 1
                }
                if owners.isEmpty {
                    kind = .unknown
                }
            }
        }

        let artworkTrackID = tracks.first(where: { $0.keys?.artworkCached == true })?.record.trackID
            ?? records.first(where: \.hasEmbeddedArtwork)?.trackID
        let years = tracks.compactMap { $0.keys?.year ?? year(fromReleaseDate: $0.record.releaseDate) }
        let discs = Set(records.compactMap(\.discNumber))
        let album = AlbumRow(
            albumID: albumID,
            title: title,
            titleSortKey: titleKey.sortKey,
            titleSection: titleKey.letter,
            artistKind: kind.rawValue,
            artistName: credit.text,
            taggedAlbumArtist: AlbumArtistResolver.taggedAlbumArtistName(for: records),
            artistSortKey: artistSort.sortKey,
            artistSection: artistSort.letter,
            trackCount: records.count,
            discCount: max(1, discs.count),
            totalDurationSeconds: records.reduce(0) { $0 + $1.durationSeconds },
            totalSizeBytes: records.reduce(Int64.zero) { $0 + $1.fileSizeBytes },
            year: mostCommonValue(years),
            genreName: mostCommon(records.compactMap(\.genreName).filter { !$0.isEmpty }),
            artworkTrackID: artworkTrackID,
            firstAddedAt: records.map(\.createdAt).min() ?? .init(timeIntervalSince1970: 0),
            latestAddedAt: records.map(\.createdAt).max() ?? .init(timeIntervalSince1970: 0),
            latestModifiedAt: records.map(\.updatedAt).max() ?? .init(timeIntervalSince1970: 0),
            derivedVersion: DatabaseFormat.browseIndexVersion,
        )
        return AlbumValues(album: album, owners: owners)
    }

    enum AlbumCredit: Equatable {
        /// No track names any artist.
        case none
        /// No album artist tag and the tracks credit different artists.
        case mixed
        case named(String, explicitNames: [String]?)

        var text: String {
            if case let .named(text, _) = self {
                return text
            }
            return ""
        }
    }

    /// The album-artist text, decided as `AlbumArtistResolver` does it, with
    /// the source's own list that belongs to that text.
    static func albumCredit(tracks: [AlbumTrack]) -> AlbumCredit {
        let records = tracks.map(\.record)
        if let tagged = AlbumArtistResolver.taggedAlbumArtistName(for: records) {
            let taggedKey = comparisonKey(tagged)
            let explicit = tracks.first {
                comparisonKey($0.record.albumArtistName ?? "") == taggedKey && $0.source?.albumArtistNames != nil
            }?.source?.albumArtistNames
            return .named(tagged, explicitNames: explicit)
        }
        let credited = tracks.filter { !$0.record.artistName.isEmpty }
        guard let first = credited.first else {
            return .none
        }
        let firstKey = comparisonKey(first.record.artistName)
        guard credited.allSatisfy({ comparisonKey($0.record.artistName) == firstKey }) else {
            return .mixed
        }
        let explicit = credited.first { $0.source?.artistNames != nil }?.source?.artistNames
        return .named(first.record.artistName, explicitNames: explicit)
    }

    // MARK: - Artists

    struct ArtistTrackCredit {
        let trackID: String
        let role: ArtistCreditRole
        let displayName: String
        let albumID: String
        let createdAt: Date
        let hasArtwork: Bool
    }

    struct ArtistOwnedAlbum {
        let albumID: String
        let role: ArtistCreditRole
        let displayName: String
        let year: Int?
        let latestAddedAt: Date
        let artworkTrackID: String?
    }

    /// The artist row of one key, or nil when nothing names it any more.
    static func artistRow(
        key: String,
        trackCredits: [ArtistTrackCredit],
        ownedAlbums: [ArtistOwnedAlbum],
        context: inout BrowseDerivationContext,
    ) -> ArtistRow? {
        guard !trackCredits.isEmpty || !ownedAlbums.isEmpty else {
            return nil
        }
        let kind = ArtistIdentity.kind(forKey: key)

        // Most frequent spelling; ties go to the most recently added, then
        // to the smaller text so the result never depends on read order.
        var votes: [String: (count: Int, latest: Date)] = [:]
        for credit in trackCredits {
            let current = votes[credit.displayName] ?? (0, .distantPast)
            votes[credit.displayName] = (current.count + 1, max(current.latest, credit.createdAt))
        }
        for album in ownedAlbums {
            let current = votes[album.displayName] ?? (0, .distantPast)
            votes[album.displayName] = (current.count + 1, max(current.latest, album.latestAddedAt))
        }
        let name = kind == .unknown ? "" : votes.max { lhs, rhs in
            if lhs.value.count != rhs.value.count {
                return lhs.value.count < rhs.value.count
            }
            if lhs.value.latest != rhs.value.latest {
                return lhs.value.latest < rhs.value.latest
            }
            return lhs.key > rhs.key
        }?.key ?? ""

        let ownedIDs = Set(ownedAlbums.filter { $0.role == .main }.map(\.albumID))
        let creditedAlbumIDs = Set(trackCredits.map(\.albumID))
        let songIDs = Set(trackCredits.filter { $0.role != .guest }.map(\.trackID))
        let guestIDs = Set(trackCredits.filter { $0.role == .guest }.map(\.trackID)).subtracting(songIDs)
        let hasMainCredit = trackCredits.contains { $0.role == .main }

        let isListed = switch kind {
        case .artist: !ownedIDs.isEmpty || hasMainCredit
        case .unknown: !songIDs.isEmpty || !guestIDs.isEmpty
        case .compilation: false
        }

        let newestOwnedArtwork = ownedAlbums
            .filter { $0.role == .main && $0.artworkTrackID != nil }
            .sorted(by: isNewerAlbum)
            .first?.artworkTrackID
        let newestTrackArtwork = trackCredits
            .filter(\.hasArtwork)
            .max { lhs, rhs in
                lhs.createdAt != rhs.createdAt ? lhs.createdAt < rhs.createdAt : lhs.trackID > rhs.trackID
            }?.trackID

        let latestAddedAt = (trackCredits.map(\.createdAt) + ownedAlbums.map(\.latestAddedAt)).max()
            ?? .init(timeIntervalSince1970: 0)
        let sort: (letter: String, sortKey: String) = switch kind {
        case .unknown: (otherLetter, unknownArtistSortKey)
        case .compilation: (otherLetter, compilationSortKey(identityKey: key))
        case .artist: context.indexKey(name, kind: .artist)
        }
        return ArtistRow(
            artistKey: key,
            name: name,
            kind: kind.rawValue,
            sortKey: sort.sortKey,
            section: sort.letter,
            isListed: isListed,
            albumCount: ownedIDs.count,
            appearsOnCount: creditedAlbumIDs.subtracting(ownedIDs).count,
            songCount: songIDs.count,
            guestSongCount: guestIDs.count,
            artworkTrackID: newestOwnedArtwork ?? newestTrackArtwork,
            latestAddedAt: latestAddedAt,
            derivedVersion: DatabaseFormat.browseIndexVersion,
        )
    }

    /// Year descending with unknown years last, then latest added
    /// descending, then album ID.
    static func isNewerAlbum(_ lhs: ArtistOwnedAlbum, _ rhs: ArtistOwnedAlbum) -> Bool {
        isNewer(
            (lhs.year, lhs.latestAddedAt, lhs.albumID),
            (rhs.year, rhs.latestAddedAt, rhs.albumID),
        )
    }

    static func isNewer(_ lhs: (Int?, Date, String), _ rhs: (Int?, Date, String)) -> Bool {
        switch (lhs.0, rhs.0) {
        case let (left?, right?) where left != right:
            return left > right
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        default:
            break
        }
        if lhs.1 != rhs.1 {
            return lhs.1 > rhs.1
        }
        return lhs.2 < rhs.2
    }

    // MARK: - Helpers

    static func comparisonKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The most common text, compared without case or surrounding space;
    /// the first spelling wins, ties go to the one seen first.
    static func mostCommon(_ texts: [String]) -> String? {
        var counts: [String: Int] = [:]
        var firstSpelling: [String: String] = [:]
        var order: [String] = []
        for text in texts {
            let key = comparisonKey(text)
            if firstSpelling[key] == nil {
                firstSpelling[key] = text
                order.append(key)
            }
            counts[key, default: 0] += 1
        }
        var best: String?
        var bestCount = 0
        for key in order where counts[key, default: 0] > bestCount {
            best = key
            bestCount = counts[key, default: 0]
        }
        return best.flatMap { firstSpelling[$0] }
    }

    static func mostCommonValue(_ values: [Int]) -> Int? {
        var counts: [Int: Int] = [:]
        var order: [Int] = []
        for value in values {
            if counts[value] == nil {
                order.append(value)
            }
            counts[value, default: 0] += 1
        }
        var best: Int?
        var bestCount = 0
        for value in order where counts[value, default: 0] > bestCount {
            best = value
            bestCount = counts[value, default: 0]
        }
        return best
    }
}
