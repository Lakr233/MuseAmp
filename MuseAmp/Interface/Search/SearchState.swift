//
//  SearchState.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

struct SearchHistoryStore {
    private let defaults: UserDefaults
    private let key: String
    private let limit: Int

    init(
        defaults: UserDefaults = .standard,
        key: String = "SearchHistory",
        limit: Int = 20,
    ) {
        self.defaults = defaults
        self.key = key
        self.limit = limit
    }

    func load() -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    func save(_ history: [String]) {
        defaults.set(history, forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }

    func record(_ query: String, in currentHistory: [String]) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return currentHistory }

        var updatedHistory = currentHistory
        updatedHistory.removeAll { $0 == trimmed }
        updatedHistory.insert(trimmed, at: 0)
        if updatedHistory.count > limit {
            updatedHistory = Array(updatedHistory.prefix(limit))
        }
        save(updatedHistory)
        return updatedHistory
    }
}
