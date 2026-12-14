import Foundation
@testable import MuseAmp
import Testing

struct CarPlayRootTabTests {
    // MARK: - Tabs

    @Test
    func `tabs run now playing, albums, songs, playlists`() {
        #expect(CarPlayRootTab.allCases == [.nowPlaying, .albums, .songs, .playlists])
        #expect(CarPlayTabSelection().tabs == CarPlayRootTab.allCases)
    }

    @Test
    func `tabs carry the iPhone's names`() {
        #expect(CarPlayRootTab.allCases.map(\.title) == [
            String(localized: "Now Playing"),
            String(localized: "Albums"),
            String(localized: "Songs"),
            String(localized: "Playlists"),
        ])
    }

    @Test
    func `each tab is named like the page it shows`() {
        let limits = CarPlayListLimits.fallback

        #expect(CarPlayRootTab.nowPlaying.title == CarPlayContentBuilder.nowPlaying(queue: [], playerIndex: nil, limits: limits).title)
        #expect(CarPlayRootTab.albums.title == CarPlayContentBuilder.albums([], recentlyPlayed: [], limits: limits).title)
        #expect(CarPlayRootTab.songs.title == CarPlayContentBuilder.songs([], limits: limits).title)
        #expect(CarPlayRootTab.playlists.title == CarPlayContentBuilder.playlists([], limits: limits).title)
    }

    // MARK: - Selection

    @Test
    func `the strip starts on its first tab`() {
        let selection = CarPlayTabSelection()

        #expect(selection.selectedTab == .nowPlaying)
        #expect(selection.selectedIndex == 0)
    }

    @Test
    func `choosing a tab switches the page`() {
        var selection = CarPlayTabSelection()

        let switchedByIndex = selection.select(at: 1)
        #expect(switchedByIndex)
        #expect(selection.selectedTab == .albums)
        #expect(selection.selectedIndex == 1)

        let switchedByTab = selection.select(.playlists)
        #expect(switchedByTab)
        #expect(selection.selectedTab == .playlists)
        #expect(selection.selectedIndex == 3)
    }

    @Test
    func `choosing the tab already shown changes nothing`() {
        var selection = CarPlayTabSelection()
        selection.select(.songs)

        let changedByIndex = selection.select(at: 2)
        let changedByTab = selection.select(.songs)

        #expect(!changedByIndex)
        #expect(!changedByTab)
        #expect(selection.selectedTab == .songs)
    }

    @Test
    func `a tap outside the strip keeps the chosen tab`() {
        var selection = CarPlayTabSelection()
        selection.select(.albums)

        let changedPastEnd = selection.select(at: 4)
        let changedBeforeStart = selection.select(at: -1)

        #expect(!changedPastEnd)
        #expect(!changedBeforeStart)
        #expect(selection.selectedTab == .albums)
    }

    @Test
    func `a strip without a tab never selects it`() {
        var selection = CarPlayTabSelection(tabs: [.albums, .songs])
        #expect(selection.selectedTab == .albums)

        let selectedMissingTab = selection.select(.nowPlaying)
        #expect(!selectedMissingTab)
        #expect(selection.selectedTab == .albums)

        let selectedSecondTab = selection.select(at: 1)
        #expect(selectedSecondTab)
        #expect(selection.selectedTab == .songs)
    }
}
