//
//  PlaybackSessionStore.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpPlayerKit

nonisolated struct JSONFileStore<Value: Codable> {
    let fileURL: URL

    func load(logOwner: Any) -> Value? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        do {
            return try JSONDecoder().decode(Value.self, from: Data(contentsOf: fileURL))
        } catch {
            AppLog.error(logOwner, "load failed error=\(error)")
            return nil
        }
    }

    @discardableResult
    func save(
        _ value: Value,
        formatting: JSONEncoder.OutputFormatting = [],
        logOwner: Any,
    ) -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = formatting
            let data = try encoder.encode(value)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
            )
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            AppLog.error(logOwner, "save failed error=\(error)")
            return false
        }
    }

    @discardableResult
    func clear(logOwner: Any) -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return false
        }
        do {
            try FileManager.default.removeItem(at: fileURL)
            return true
        } catch {
            AppLog.error(logOwner, "clear failed error=\(error)")
            return false
        }
    }
}

nonisolated struct PlaybackSessionStore {
    let fileURL: URL
    private let store: JSONFileStore<PersistedPlaybackSession>

    init(fileURL: URL) {
        self.fileURL = fileURL
        store = JSONFileStore(fileURL: fileURL)
    }

    func load() -> PersistedPlaybackSession? {
        guard let session = store.load(logOwner: self) else {
            return nil
        }
        AppLog.info(self, "load restored session trackCount=\(session.queue.count) current=\(session.currentTrackID)")
        return session
    }

    func save(_ session: PersistedPlaybackSession) {
        if store.save(session, formatting: [.prettyPrinted, .sortedKeys], logOwner: self) {
            AppLog.verbose(self, "save persisted trackCount=\(session.queue.count)")
        }
    }

    func clear() {
        if store.clear(logOwner: self) {
            AppLog.info(self, "clear removed session file")
        }
    }
}

nonisolated struct PersistedPlaybackSession: Codable {
    let queue: [PersistedPlaybackTrack]
    let currentTrackID: String
    let currentIndex: Int
    let currentTime: TimeInterval
    let shuffled: Bool
    let repeatMode: RepeatMode
    let source: PlaybackSource?
    let shouldResumePlayback: Bool
}

nonisolated struct PersistedPlaybackTrack: Codable {
    let id: String
    let title: String
    let artistName: String
    let albumName: String?
    let albumID: String?
    let artworkURL: String?
    let durationInSeconds: TimeInterval?
    let localRelativePath: String?
}
