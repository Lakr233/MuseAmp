//
//  SearchState.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import ConfigurableKit
import Foundation

/// Recent searches in user defaults; the session keeps them in order.
///
/// While the Search History switch in Settings > Advanced is off, nothing is
/// recorded or shown, and the stored entries stay for when it is back on.
struct SearchHistoryStore {
    var key = "SearchHistory"
    /// The preference behind the switch; tests pass a key of their own.
    var enabledKey = AppPreferences.searchHistoryEnabledKey
    let defaults = UserDefaults.standard

    var isEnabled: Bool {
        AppPreferences.isHistoryEnabled(forKey: enabledKey)
    }

    /// Fires when the switch changes, not for its current value.
    var enabledChanges: AnyPublisher<Bool, Never> {
        ConfigurableKit.publisher(forKey: enabledKey, type: Bool.self)
            .dropFirst()
            .map { $0 ?? true }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    func load() -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    /// What the Search screen lists.
    func shownHistory() -> [String] {
        isEnabled ? load() : []
    }

    func save(_ history: [String]) {
        defaults.set(history, forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}
