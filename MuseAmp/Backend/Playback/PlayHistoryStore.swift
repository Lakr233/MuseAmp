//
//  PlayHistoryStore.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/11/20.
//

import Foundation

nonisolated struct PlayHistoryEntry: Codable, Equatable, Sendable {
    let trackID: String
    var albumID: String?
    var lastPlayedAt: Date
    var playCount: Int
}

/// Keeps when each song was last played, on this device only. The file lives
/// next to the saved playback state, which is excluded from backups and is
/// never part of a transfer.
///
/// Nothing is recorded while the Play History switch in Settings > Advanced
/// is off; turning it off there also clears what was kept.
@MainActor
final class PlayHistoryStore {
    nonisolated static let qualifyingPlaySeconds: TimeInterval = 30

    let fileURL: URL
    /// The preference behind the switch; tests pass a key of their own.
    let enabledKey: String
    private let store: JSONFileStore<[PlayHistoryEntry]>
    private(set) var entries: [String: PlayHistoryEntry]

    init(fileURL: URL, enabledKey: String = AppPreferences.playHistoryEnabledKey) {
        self.fileURL = fileURL
        self.enabledKey = enabledKey
        let store = JSONFileStore<[PlayHistoryEntry]>(fileURL: fileURL)
        self.store = store
        let list = store.load(logOwner: Self.self) ?? []
        entries = Dictionary(list.map { ($0.trackID, $0) }) { lhs, rhs in
            lhs.lastPlayedAt < rhs.lastPlayedAt ? rhs : lhs
        }
    }

    var isEmpty: Bool {
        entries.isEmpty
    }

    var isRecordingEnabled: Bool {
        AppPreferences.isHistoryEnabled(forKey: enabledKey)
    }

    /// A play counts once its listened time passes 30 seconds or reaches half
    /// of the song, whichever comes first.
    nonisolated static func countsAsPlayed(listenedSeconds: TimeInterval, duration: TimeInterval) -> Bool {
        if listenedSeconds > qualifyingPlaySeconds {
            return true
        }
        guard duration.isFinite, duration > 0 else {
            return false
        }
        return !(listenedSeconds < duration / 2)
    }

    func recordPlay(trackID: String, albumID: String?, at date: Date = Date()) {
        guard !trackID.isEmpty else {
            return
        }
        guard isRecordingEnabled else {
            AppLog.verbose(self, "recordPlay skipped, play history is off")
            return
        }
        var entry = entries[trackID] ?? PlayHistoryEntry(
            trackID: trackID,
            albumID: albumID,
            lastPlayedAt: date,
            playCount: 0,
        )
        if let albumID, !albumID.isEmpty {
            entry.albumID = albumID
        }
        entry.lastPlayedAt = date
        entry.playCount += 1
        entries[trackID] = entry
        AppLog.info(self, "recordPlay trackID=\(trackID) playCount=\(entry.playCount)")
        save()
        NotificationCenter.default.post(name: .playHistoryDidChange, object: self)
    }

    /// When each song was last played, by track ID.
    func trackLastPlayedDates() -> [String: Date] {
        entries.mapValues(\.lastPlayedAt)
    }

    /// The latest play of any song in each album.
    func albumLastPlayedDates() -> [String: Date] {
        var result: [String: Date] = [:]
        for entry in entries.values {
            guard let albumID = entry.albumID, !albumID.isEmpty else {
                continue
            }
            if let existing = result[albumID], !(existing < entry.lastPlayedAt) {
                continue
            }
            result[albumID] = entry.lastPlayedAt
        }
        return result
    }

    func clear() {
        entries.removeAll()
        store.clear(logOwner: self)
        AppLog.info(self, "clear removed play history")
        NotificationCenter.default.post(name: .playHistoryDidChange, object: self)
    }

    /// Played items first, most recent first; items never played keep the
    /// order they arrived in, after every played one.
    nonisolated static func sortedByRecentlyPlayed<Item>(
        _ items: [Item],
        lastPlayedAt: (Item) -> Date?,
    ) -> [Item] {
        var played: [(offset: Int, interval: TimeInterval, item: Item)] = []
        var neverPlayed: [Item] = []
        for (offset, item) in items.enumerated() {
            if let date = lastPlayedAt(item) {
                played.append((offset, date.timeIntervalSinceReferenceDate, item))
            } else {
                neverPlayed.append(item)
            }
        }
        played.sort { lhs, rhs in
            if lhs.interval != rhs.interval {
                return lhs.interval > rhs.interval
            }
            return lhs.offset < rhs.offset
        }
        return played.map(\.item) + neverPlayed
    }

    private func save() {
        store.save(
            Array(entries.values).sorted { $0.trackID < $1.trackID },
            formatting: [.sortedKeys],
            logOwner: self,
        )
    }
}
