//
//  SearchState.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

/// Recent searches in user defaults; the session keeps them in order.
struct SearchHistoryStore {
    var key = "SearchHistory"
    let defaults = UserDefaults.standard

    func load() -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    func save(_ history: [String]) {
        defaults.set(history, forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}
