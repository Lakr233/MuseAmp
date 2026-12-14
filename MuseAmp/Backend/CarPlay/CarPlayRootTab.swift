//
//  CarPlayRootTab.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/14.
//

import Foundation

/// The pages of the CarPlay root list, in the order its tab strip shows
/// them. They are named as on iPhone.
nonisolated enum CarPlayRootTab: CaseIterable, Hashable {
    case nowPlaying
    case albums
    case songs
    case playlists

    var title: String {
        switch self {
        case .nowPlaying:
            String(localized: "Now Playing")
        case .albums:
            String(localized: "Albums")
        case .songs:
            String(localized: "Songs")
        case .playlists:
            String(localized: "Playlists")
        }
    }
}

/// The page the CarPlay root list shows. It starts on the first tab and
/// stays on the chosen one until another tab is chosen, whatever the
/// list's content does in between.
nonisolated struct CarPlayTabSelection: Equatable {
    let tabs: [CarPlayRootTab]
    private(set) var selectedTab: CarPlayRootTab

    init(tabs: [CarPlayRootTab] = CarPlayRootTab.allCases) {
        self.tabs = tabs
        selectedTab = tabs.first ?? .nowPlaying
    }

    var selectedIndex: Int {
        tabs.firstIndex(of: selectedTab) ?? 0
    }

    /// Chooses the tab at `index` in the strip. Returns whether the page
    /// changed; an index outside the strip changes nothing.
    @discardableResult
    mutating func select(at index: Int) -> Bool {
        guard tabs.indices.contains(index) else {
            return false
        }
        return select(tabs[index])
    }

    /// Chooses `tab`. Returns whether the page changed.
    @discardableResult
    mutating func select(_ tab: CarPlayRootTab) -> Bool {
        guard tabs.contains(tab), tab != selectedTab else {
            return false
        }
        selectedTab = tab
        return true
    }
}
