//
//  IndexStore+Browse.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

/// Browse reads over the derived tables. They assume the browse index is
/// ready; `DatabaseManager` picks the slower path otherwise.
extension IndexStore {
    // MARK: - Songs

    private static let songColumns: [any ResultColumnConvertible] = [
        TrackRow.Properties.trackID,
        TrackRow.Properties.albumID,
        TrackRow.Properties.title,
        TrackRow.Properties.artistName,
        TrackRow.Properties.albumTitle,
        TrackRow.Properties.durationSeconds,
        TrackRow.Properties.relativePath,
    ]

    func songRows(
        order: LibrarySongOrder,
        scope: LibrarySongScope,
        limit: Int? = nil,
    ) throws -> (rows: [LibrarySongRow], sections: [LibraryIndexSection]) {
        let sectionColumn: TrackKeysRow.Properties? = switch order {
        case .title: .titleSection
        case .artist: .artistSection
        case .album: .albumSection
        case .recentlyAdded, .duration: nil
        }
        var columns = Self.songColumns
        if let sectionColumn {
            columns.append(sectionColumn)
        }
        let rows = try database.getRows(
            on: columns,
            fromTable: TrackRow.tableName,
            where: songCondition(scope),
            orderBy: Self.songOrdering(order),
            limit: limit,
        )
        var songs: [LibrarySongRow] = []
        songs.reserveCapacity(rows.count)
        var letters: [String] = []
        if sectionColumn != nil {
            letters.reserveCapacity(rows.count)
        }
        for row in rows where row.count >= 7 {
            songs.append(LibrarySongRow(
                trackID: row[0].stringValue,
                albumID: row[1].stringValue,
                title: row[2].stringValue,
                artistName: row[3].stringValue,
                albumTitle: row[4].stringValue,
                durationSeconds: row[5].doubleValue,
                relativePath: row[6].stringValue,
            ))
            if sectionColumn != nil, row.count == 8 {
                letters.append(row[7].stringValue)
            }
        }
        let sections = sectionColumn == nil ? [] : Self.sections(letters: letters)
        return (songs, sections)
    }

    private func songCondition(_ scope: LibrarySongScope) -> (any ExpressionConvertible)? {
        switch scope {
        case .all:
            return nil
        case let .album(id):
            return TrackRow.Properties.albumID == id
        case let .artist(key, roles):
            let credited = StatementSelect()
                .select(TrackArtistRow.Properties.trackID)
                .from(TrackArtistRow.tableName)
                .where(TrackArtistRow.Properties.artistKey == key && TrackArtistRow.Properties.role.in(roles.roleValues))
            return TrackRow.Properties.trackID.in(credited)
        }
    }

    private static func songOrdering(_ order: LibrarySongOrder) -> [any OrderingTermConvertible] {
        let albumOrder: [any OrderingTermConvertible] = [
            OrderingTerm(with: TrackRow.Properties.discNumber.isNull()).order(.ascending),
            TrackRow.Properties.discNumber.order(.ascending),
            OrderingTerm(with: TrackRow.Properties.trackNumber.isNull()).order(.ascending),
            TrackRow.Properties.trackNumber.order(.ascending),
            TrackKeysRow.Properties.titleSortKey.order(.ascending),
            TrackRow.Properties.trackID.order(.ascending),
        ]
        switch order {
        case .title:
            return [TrackKeysRow.Properties.titleSortKey.order(.ascending), TrackRow.Properties.trackID.order(.ascending)]
        case .artist:
            return [
                TrackKeysRow.Properties.artistSortKey.order(.ascending),
                TrackKeysRow.Properties.albumSortKey.order(.ascending),
                TrackRow.Properties.albumID.order(.ascending),
            ] + albumOrder
        case .album:
            return [
                TrackKeysRow.Properties.albumSortKey.order(.ascending),
                TrackRow.Properties.albumID.order(.ascending),
            ] + albumOrder
        case .recentlyAdded:
            return [TrackRow.Properties.createdAt.order(.descending), TrackRow.Properties.trackID.order(.ascending)]
        case .duration:
            return [
                TrackRow.Properties.durationSeconds.order(.descending),
                TrackKeysRow.Properties.titleSortKey.order(.ascending),
                TrackRow.Properties.trackID.order(.ascending),
            ]
        }
    }

    /// One section per run of equal letters. Rows sorted by a key that
    /// starts with its letter rank give one run per letter.
    static func sections(letters: [String]) -> [LibraryIndexSection] {
        var sections: [LibraryIndexSection] = []
        var start = 0
        for index in letters.indices where index == letters.count - 1 || letters[index + 1] != letters[index] {
            let letter = letters[index].isEmpty ? BrowseDerivation.otherLetter : letters[index]
            sections.append(LibraryIndexSection(letter: letter, range: start ..< index + 1))
            start = index + 1
        }
        return sections
    }

    // MARK: - Albums

    func albumRows(
        order: LibraryAlbumOrder,
        scope: LibraryAlbumScope,
    ) throws -> (albums: [AlbumGroup], sections: [LibraryIndexSection]) {
        let condition: (any ExpressionConvertible)? = switch scope {
        case .all:
            nil
        case let .ownedBy(artistKey):
            AlbumRow.Properties.albumID.in(ownedAlbumIDs(artistKey: artistKey))
        case let .appearsOn(artistKey):
            try AlbumRow.Properties.albumID.in(Array(appearsOnAlbumIDs(artistKey: artistKey)))
        }
        let ordering: [any OrderingTermConvertible] = switch order {
        case .title:
            [AlbumRow.Properties.titleSortKey.order(.ascending), AlbumRow.Properties.albumID.order(.ascending)]
        case .artist:
            [
                AlbumRow.Properties.artistSortKey.order(.ascending),
                AlbumRow.Properties.titleSortKey.order(.ascending),
                AlbumRow.Properties.albumID.order(.ascending),
            ]
        case .recentlyAdded:
            [AlbumRow.Properties.latestAddedAt.order(.descending), AlbumRow.Properties.albumID.order(.ascending)]
        case .trackCount:
            [
                AlbumRow.Properties.trackCount.order(.descending),
                AlbumRow.Properties.titleSortKey.order(.ascending),
                AlbumRow.Properties.albumID.order(.ascending),
            ]
        case .duration:
            [
                AlbumRow.Properties.totalDurationSeconds.order(.descending),
                AlbumRow.Properties.titleSortKey.order(.ascending),
                AlbumRow.Properties.albumID.order(.ascending),
            ]
        }
        let rows: [AlbumRow] = try database.getObjects(fromTable: AlbumRow.tableName, where: condition, orderBy: ordering)
        let owners = try albumOwners(forAlbumIDs: scope == .all ? nil : rows.map(\.albumID))
        let albums = rows.map { $0.toModel(owners: owners[$0.albumID] ?? []) }
        let sections: [LibraryIndexSection] = switch order {
        case .title: Self.sections(letters: rows.map(\.titleSection))
        case .artist: Self.sections(letters: rows.map(\.artistSection))
        case .recentlyAdded, .trackCount, .duration: []
        }
        return (albums, sections)
    }

    func albumRow(albumID: String) throws -> AlbumGroup? {
        guard let row: AlbumRow = try database.getObject(fromTable: AlbumRow.tableName, where: AlbumRow.Properties.albumID == albumID) else {
            return nil
        }
        let owners = try albumOwners(forAlbumIDs: [albumID])
        return row.toModel(owners: owners[albumID] ?? [])
    }

    private func ownedAlbumIDs(artistKey: String) -> StatementSelect {
        StatementSelect()
            .select(AlbumArtistRow.Properties.albumID)
            .from(AlbumArtistRow.tableName)
            .where(AlbumArtistRow.Properties.artistKey == artistKey && AlbumArtistRow.Properties.role == ArtistCreditRole.main.rawValue)
    }

    /// Albums with a track that names the artist in any role, minus those
    /// it owns as a main credit. An album where it is only an also-on owner
    /// (Nick Cave on "Nick Cave & The Bad Seeds") stays here, so it is never
    /// missing from both lists.
    private func appearsOnAlbumIDs(artistKey: String) throws -> Set<String> {
        let credited = StatementSelect()
            .select(TrackArtistRow.Properties.trackID)
            .from(TrackArtistRow.tableName)
            .where(TrackArtistRow.Properties.artistKey == artistKey)
        let albumIDs = try database.getDistinctColumn(
            on: TrackRow.Properties.albumID,
            fromTable: TrackRow.tableName,
            where: TrackRow.Properties.trackID.in(credited),
        ).map(\.stringValue)
        let owned = try database.getColumn(
            on: AlbumArtistRow.Properties.albumID,
            fromTable: AlbumArtistRow.tableName,
            where: AlbumArtistRow.Properties.artistKey == artistKey && AlbumArtistRow.Properties.role == ArtistCreditRole.main.rawValue,
        ).map(\.stringValue)
        return Set(albumIDs).subtracting(owned)
    }

    /// Owners by album ID, in credit order; every album when nil.
    func albumOwners(forAlbumIDs albumIDs: [String]?) throws -> [String: [ArtistCredit]] {
        var rows: [AlbumArtistRow] = []
        if let albumIDs {
            for chunk in QueryChunking.chunks(of: albumIDs) {
                try rows += database.getObjects(fromTable: AlbumArtistRow.tableName, where: AlbumArtistRow.Properties.albumID.in(chunk)) as [AlbumArtistRow]
            }
        } else {
            rows = try database.getObjects(fromTable: AlbumArtistRow.tableName)
        }
        var result: [String: [ArtistCredit]] = [:]
        for row in rows {
            result[row.albumID, default: []].append(ArtistCredit(
                key: row.artistKey,
                name: row.displayName,
                role: ArtistCreditRole(rawValue: row.role) ?? .main,
                position: row.position,
            ))
        }
        for key in result.keys {
            result[key]?.sort { $0.position < $1.position }
        }
        return result
    }

    // MARK: - Artists

    func artistRows(order: LibraryArtistOrder, includeUnlisted: Bool) throws -> (artists: [LibraryArtist], sections: [LibraryIndexSection]) {
        let ordering: [any OrderingTermConvertible] = switch order {
        case .name:
            [ArtistRow.Properties.sortKey.order(.ascending), ArtistRow.Properties.artistKey.order(.ascending)]
        case .recentlyAdded:
            [
                ArtistRow.Properties.latestAddedAt.order(.descending),
                ArtistRow.Properties.sortKey.order(.ascending),
                ArtistRow.Properties.artistKey.order(.ascending),
            ]
        case .songCount:
            [
                ArtistRow.Properties.songCount.order(.descending),
                ArtistRow.Properties.sortKey.order(.ascending),
                ArtistRow.Properties.artistKey.order(.ascending),
            ]
        }
        // Not `includeUnlisted ? nil : expr`: the nil literal would become
        // SQL NULL and match no row.
        let listedOnly: WCDBSwift.Expression? = includeUnlisted ? Optional.none : ArtistRow.Properties.isListed == true
        var rows: [ArtistRow] = try database.getObjects(
            fromTable: ArtistRow.tableName,
            where: listedOnly,
            orderBy: ordering,
        )
        // The unknown artist is always the last row.
        if order != .name, let index = rows.firstIndex(where: { $0.kind == ArtistKind.unknown.rawValue }) {
            rows.append(rows.remove(at: index))
        }
        let sections = order == .name ? Self.sections(letters: rows.map(\.section)) : []
        return (rows.map { $0.toModel() }, sections)
    }

    func artistRow(key: String) throws -> LibraryArtist? {
        let row: ArtistRow? = try database.getObject(fromTable: ArtistRow.tableName, where: ArtistRow.Properties.artistKey == key)
        return row?.toModel()
    }

    /// Credits by track ID, in credit order.
    func credits(forTrackIDs trackIDs: some Collection<String>) throws -> [String: [ArtistCredit]] {
        var result: [String: [ArtistCredit]] = [:]
        for chunk in QueryChunking.chunks(of: trackIDs) {
            let rows: [TrackArtistRow] = try database.getObjects(
                fromTable: TrackArtistRow.tableName,
                where: TrackArtistRow.Properties.trackID.in(chunk),
            )
            for row in rows {
                result[row.trackID, default: []].append(row.credit)
            }
        }
        for key in result.keys {
            result[key]?.sort { $0.position < $1.position }
        }
        return result
    }

    /// Downloaded songs of an artist in play order: its tracks as main or
    /// also-on credit, newest album first (year, then date added), each
    /// album in track order; then its guest appearances in the same order.
    func artistPlaybackQueue(key: String) throws -> [LibrarySongRow] {
        let credits: [TrackArtistRow] = try database.getObjects(
            fromTable: TrackArtistRow.tableName,
            where: TrackArtistRow.Properties.artistKey == key,
        )
        guard !credits.isEmpty else {
            return []
        }
        var isGuest: [String: Bool] = [:]
        for credit in credits {
            let guest = credit.role == ArtistCreditRole.guest.rawValue
            isGuest[credit.trackID] = (isGuest[credit.trackID] ?? true) && guest
        }
        let ids = Array(isGuest.keys)
        var columns = Self.songColumns
        columns += [
            TrackRow.Properties.discNumber,
            TrackRow.Properties.trackNumber,
            TrackKeysRow.Properties.titleSortKey,
        ] as [any ResultColumnConvertible]
        struct Entry {
            let row: LibrarySongRow
            let disc: Int?
            let number: Int?
            let titleKey: String
        }
        var entries: [Entry] = []
        for chunk in QueryChunking.chunks(of: ids) {
            let rows = try database.getRows(on: columns, fromTable: TrackRow.tableName, where: TrackRow.Properties.trackID.in(chunk))
            for row in rows where row.count == 10 {
                entries.append(Entry(
                    row: LibrarySongRow(
                        trackID: row[0].stringValue,
                        albumID: row[1].stringValue,
                        title: row[2].stringValue,
                        artistName: row[3].stringValue,
                        albumTitle: row[4].stringValue,
                        durationSeconds: row[5].doubleValue,
                        relativePath: row[6].stringValue,
                    ),
                    disc: row[7].type == .null ? nil : Int(row[7].int64Value),
                    number: row[8].type == .null ? nil : Int(row[8].int64Value),
                    titleKey: row[9].stringValue,
                ))
            }
        }
        let albumIDs = Set(entries.map(\.row.albumID))
        var albums: [String: AlbumRow] = [:]
        for chunk in QueryChunking.chunks(of: albumIDs) {
            let rows: [AlbumRow] = try database.getObjects(fromTable: AlbumRow.tableName, where: AlbumRow.Properties.albumID.in(chunk))
            for row in rows {
                albums[row.albumID] = row
            }
        }
        func albumIsNewer(_ lhs: String, _ rhs: String) -> Bool {
            let left = albums[lhs]
            let right = albums[rhs]
            return BrowseDerivation.isNewer(
                (left?.year, left?.latestAddedAt ?? .distantPast, lhs),
                (right?.year, right?.latestAddedAt ?? .distantPast, rhs),
            )
        }
        entries.sort { lhs, rhs in
            let leftGuest = isGuest[lhs.row.trackID] ?? false
            let rightGuest = isGuest[rhs.row.trackID] ?? false
            if leftGuest != rightGuest {
                return !leftGuest
            }
            if lhs.row.albumID != rhs.row.albumID {
                return albumIsNewer(lhs.row.albumID, rhs.row.albumID)
            }
            if lhs.disc != rhs.disc {
                return (lhs.disc ?? .max) < (rhs.disc ?? .max)
            }
            if lhs.number != rhs.number {
                return (lhs.number ?? .max) < (rhs.number ?? .max)
            }
            if lhs.titleKey != rhs.titleKey {
                return lhs.titleKey < rhs.titleKey
            }
            return lhs.row.trackID < rhs.row.trackID
        }
        return entries.map(\.row)
    }

    func knownCreditKeys() throws -> Set<String> {
        try knownKeysCache.current(load: maintainer.loadKnownKeys)
    }
}

extension AlbumRow {
    func toModel(owners: [ArtistCredit]) -> AlbumGroup {
        let kind = ArtistKind(rawValue: artistKind) ?? .unknown
        let displayArtist = !artistName.isEmpty ? artistName : (kind == .compilation ? AlbumArtistResolver.variousArtistsName : "")
        return AlbumGroup(
            albumID: albumID,
            albumTitle: title,
            artistName: displayArtist,
            albumArtistName: taggedAlbumArtist,
            trackCount: trackCount,
            artworkTrackID: artworkTrackID,
            totalDurationSeconds: totalDurationSeconds,
            latestModifiedAt: latestModifiedAt,
            year: year,
            genreName: genreName,
            latestAddedAt: latestAddedAt,
            totalSizeBytes: totalSizeBytes,
            artistKind: kind,
            owners: owners,
        )
    }
}

extension IndexStore {
    /// Full rows of a song scope, for the slower path.
    func tracks(in scope: LibrarySongScope) throws -> [AudioTrackRecord] {
        switch scope {
        case .all:
            return try allTracks()
        case let .album(id):
            return try tracks(inAlbumID: id)
        case let .artist(key, roles):
            guard browseEnabled else {
                return []
            }
            let ids = try database.getColumn(
                on: TrackArtistRow.Properties.trackID,
                fromTable: TrackArtistRow.tableName,
                where: TrackArtistRow.Properties.artistKey == key && TrackArtistRow.Properties.role.in(roles.roleValues),
            ).map(\.stringValue)
            return try Array(tracks(byIDs: ids).values)
        }
    }
}
