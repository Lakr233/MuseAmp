//
//  AlbumPagePresentation.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

/// What a track row shows on its trailing edge (UI 7.3). A downloaded row
/// is plain; every other row carries a mark, so state is never colour alone.
nonisolated enum AlbumTrackMark: Hashable {
    case none
    /// Not on the device. Offline or with the server unreachable the row is
    /// dimmed, because tapping it can only queue a download.
    case notDownloaded(isDimmed: Bool)
    /// Queued or running; `progress` is nil while it waits.
    case downloading(progress: Double?)
    case failed
}

/// The buttons under the album header (UI 7.2).
nonisolated enum AlbumHeaderAction: Hashable {
    case play(isEnabled: Bool)
    case shuffle(isEnabled: Bool)
    /// Nothing is downloaded: takes the place of Play and Shuffle.
    case download
    case downloadMore(count: Int)
    /// Some songs are queued or downloading; opens Downloads.
    case downloading(downloaded: Int, total: Int)
}

/// One disc of the track list. `number` is nil when the album has a single
/// disc, which then gets no heading.
nonisolated struct AlbumDisc: Hashable {
    let number: Int?
    let rows: [ResolvedAlbumTrack]
}

/// The album page's view rules without views, so they are tested directly.
nonisolated enum AlbumPagePresentation {
    // MARK: Rows

    static func mark(
        isDownloaded: Bool,
        downloadState: ActiveDownloadTask.State?,
        progress: Double,
        availability: CatalogAvailability,
    ) -> AlbumTrackMark {
        if isDownloaded {
            return .none
        }
        switch downloadState {
        case .failed:
            return .failed
        case .downloading, .finalizing:
            return .downloading(progress: min(max(progress, 0), 1))
        case .waiting, .waitingForNetwork, .resolving, .paused:
            return .downloading(progress: nil)
        case nil:
            return .notDownloaded(isDimmed: !canReachServer(availability))
        }
    }

    /// Offline, unreachable and "no server" all mean a song cannot be
    /// fetched now. `.unknown` is the moment before the first network
    /// report and is not treated as offline.
    static func canReachServer(_ availability: CatalogAvailability) -> Bool {
        switch availability {
        case .available, .unknown:
            true
        case .offline, .unreachable, .notConfigured:
            false
        }
    }

    /// The rows whose cells must be configured again after an update: rows
    /// that changed, rows whose download changed, and, when the server
    /// becomes reachable or unreachable, every row, since that dims or
    /// undims every song that is not downloaded. New rows are inserted, not
    /// reconfigured, so they are left out.
    static func rowsToReconfigure(
        previous: [ResolvedAlbumTrack],
        current: [ResolvedAlbumTrack],
        previousAvailability: CatalogAvailability?,
        availability: CatalogAvailability,
        changedSongIDs: Set<String>,
    ) -> [String] {
        let previousByID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let reachabilityChanged = previousAvailability.map {
            canReachServer($0) != canReachServer(availability)
        } ?? false
        return current.compactMap { row in
            guard let before = previousByID[row.id] else {
                return nil
            }
            guard before != row || reachabilityChanged || changedSongIDs.contains(row.songID) else {
                return nil
            }
            return row.id
        }
    }

    /// The row's artist is shown only when it differs from the album's, or
    /// on a compilation, where every row names its own artist.
    static func showsArtist(of row: ResolvedAlbumTrack, in album: ResolvedAlbum) -> Bool {
        let rowKey = ArtistIdentity.key(for: row.artistName)
        guard !rowKey.isEmpty else {
            return false
        }
        if album.isCompilation {
            return true
        }
        return rowKey != ArtistIdentity.key(for: album.artistLine)
    }

    /// Rows split by disc when the album has two or more; one unnamed group
    /// otherwise. Rows without a disc number belong to disc 1.
    static func discs(of rows: [ResolvedAlbumTrack]) -> [AlbumDisc] {
        var order: [Int] = []
        var rowsByDisc: [Int: [ResolvedAlbumTrack]] = [:]
        for row in rows {
            let disc = max(row.discNumber ?? 1, 1)
            if rowsByDisc[disc] == nil {
                order.append(disc)
            }
            rowsByDisc[disc, default: []].append(row)
        }
        guard order.count > 1 else {
            return rows.isEmpty ? [] : [AlbumDisc(number: nil, rows: rows)]
        }
        return order.map { AlbumDisc(number: $0, rows: rowsByDisc[$0] ?? []) }
    }

    // MARK: Header

    /// "2003, 11 songs, 46 min": the year when known, then the count and
    /// length of the rows on the page.
    static func headerDetail(year: Int?, rows: [ResolvedAlbumTrack]) -> String {
        var parts: [String] = []
        if let year {
            parts.append(String(year))
        }
        if !rows.isEmpty {
            parts.append(LibrarySummaryText.songsAndDuration(count: rows.count, seconds: totalSeconds(of: rows)))
        }
        return parts.joinedForDisplay
    }

    /// Count and length of the rows on the page (UI 7.6), as the header
    /// words them.
    static func footerSummary(rows: [ResolvedAlbumTrack]) -> String? {
        guard !rows.isEmpty else {
            return nil
        }
        return LibrarySummaryText.songsAndDuration(count: rows.count, seconds: totalSeconds(of: rows))
    }

    /// The buttons for the album's songs. A song listed twice counts once.
    static func headerActions(
        songIDs: [String],
        downloaded: Set<String>,
        activeDownloads: Set<String>,
    ) -> [AlbumHeaderAction] {
        var seen: Set<String> = []
        let unique = songIDs.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else {
            return [.play(isEnabled: false), .shuffle(isEnabled: false)]
        }
        let downloadedCount = unique.count { downloaded.contains($0) }
        let activeCount = unique.count { !downloaded.contains($0) && activeDownloads.contains($0) }

        var actions: [AlbumHeaderAction] = []
        if downloadedCount > 0 {
            actions.append(.play(isEnabled: true))
            actions.append(.shuffle(isEnabled: true))
        }
        if activeCount > 0 {
            actions.append(.downloading(downloaded: downloadedCount, total: unique.count))
        } else if downloadedCount == 0 {
            actions.append(.download)
        } else if downloadedCount < unique.count {
            actions.append(.downloadMore(count: unique.count - downloadedCount))
        }
        return actions
    }

    private static func totalSeconds(of rows: [ResolvedAlbumTrack]) -> Double {
        rows.reduce(0) { $0 + ($1.durationSeconds ?? 0) }
    }
}
