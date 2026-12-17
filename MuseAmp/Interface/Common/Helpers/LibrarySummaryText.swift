//
//  LibrarySummaryText.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

/// The counts and total time shown under artists, albums and playlists.
/// Every screen words and rounds them here, so a list row and the page it
/// opens never disagree.
nonisolated enum LibrarySummaryText {
    static func songCount(_ count: Int) -> String {
        count == 1 ? String(localized: "1 song") : String(localized: "\(count) songs")
    }

    static func albumCount(_ count: Int) -> String {
        count == 1 ? String(localized: "1 album") : String(localized: "\(count) albums")
    }

    /// "3 albums, 27 songs" for an artist; a part is left out at zero.
    static func artistCounts(albums: Int, songs: Int) -> String {
        [albums > 0 ? albumCount(albums) : "", songs > 0 ? songCount(songs) : ""].joinedForDisplay
    }

    /// Rounded to the nearest minute, and at least one. Nil when the length
    /// is not known.
    static func duration(seconds: Double) -> String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        let totalMinutes = max(Int((seconds / 60).rounded()), 1)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 {
            return String(localized: "\(minutes) min")
        }
        if minutes == 0 {
            return String(localized: "\(hours) hr")
        }
        return String(localized: "\(hours) hr \(minutes) min")
    }

    static func songsAndDuration(count: Int, seconds: Double) -> String {
        [songCount(count), duration(seconds: seconds)].compactMap(\.self).joinedForDisplay
    }

    static func songsAndDuration(of entries: [PlaylistEntry]) -> String {
        let milliseconds = entries.compactMap(\.durationMillis).reduce(0, +)
        return songsAndDuration(count: entries.count, seconds: Double(milliseconds) / 1000)
    }
}
