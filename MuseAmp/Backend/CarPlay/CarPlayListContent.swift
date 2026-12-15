//
//  CarPlayListContent.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

import Foundation
import MuseAmpDatabaseKit

/// The limits a car places on one list. CarPlay discards anything past
/// them, so the content is fitted before it reaches a template.
nonisolated struct CarPlayListLimits: Equatable {
    let maximumItemCount: Int
    let maximumSectionCount: Int

    /// Used before a car reports its own limits.
    static let fallback = CarPlayListLimits(maximumItemCount: 100, maximumSectionCount: 10)

    /// The limits left for content after `items` rows in `sections`
    /// sections are taken by something else in the same list.
    func reserving(items: Int, sections: Int) -> CarPlayListLimits {
        CarPlayListLimits(
            maximumItemCount: max(maximumItemCount - items, 0),
            maximumSectionCount: max(maximumSectionCount - sections, 0),
        )
    }
}

/// Artwork a row shows, resolved to an image by the CarPlay interface.
nonisolated enum CarPlayArtwork: Hashable {
    case none
    /// The cached artwork of a library song.
    case track(id: String)
    /// A playlist cover, either its own image or one built from its songs.
    case playlist(id: UUID)
    /// Artwork referenced by a queued song: a local file or a remote image.
    case url(URL)
    /// A system symbol for an action row, such as Play or Shuffle.
    case symbol(String)

    /// Whether the image has to be read from disk or the network.
    var needsLoading: Bool {
        switch self {
        case .none, .symbol:
            false
        case .track, .playlist, .url:
            true
        }
    }
}

/// What selecting a row does.
nonisolated enum CarPlayRowAction: Hashable {
    /// Plays an album in track order, from a song or from the start.
    case playAlbum(albumID: String, startTrackID: String?, shuffle: Bool)
    /// Plays every song in the library in the Songs order.
    case playLibrary(startTrackID: String?, shuffle: Bool)
    /// Plays a playlist, from one of its entries or from the start. The
    /// entry is found again when the row is selected, because the playlist
    /// can change before the list refreshes.
    case playPlaylist(id: UUID, startEntryID: String?, shuffle: Bool)
    case openAlbum(albumID: String)
    case openPlaylist(id: UUID)
    /// Jumps to a song in the playback queue. The position is where the
    /// song was when the list was built. The song is looked up again when
    /// the row is selected, because the queue can move before the list
    /// refreshes.
    case skipToQueueTrack(trackID: String, queueIndex: Int)
    /// Opens the full player, the shared Now Playing screen.
    case showNowPlaying
}

/// Where a playlist row starts playback.
nonisolated enum CarPlayPlaylistStart: Equatable {
    /// The Play and Shuffle rows start from the top.
    case beginning
    case entry(index: Int)
    /// The row's song was removed from the playlist.
    case removed
}

nonisolated struct CarPlayRow: Hashable, Identifiable {
    let id: String
    let title: String
    let detail: String?
    let artwork: CarPlayArtwork
    let action: CarPlayRowAction
    /// The song this row stands for, so it can show the playing indicator.
    let trackID: String?

    init(
        id: String,
        title: String,
        detail: String? = nil,
        artwork: CarPlayArtwork = .none,
        action: CarPlayRowAction,
        trackID: String? = nil,
    ) {
        self.id = id
        self.title = title
        self.detail = detail?.nilIfEmpty
        self.artwork = artwork
        self.action = action
        self.trackID = trackID
    }

    var opensDetail: Bool {
        switch action {
        case .openAlbum, .openPlaylist:
            true
        default:
            false
        }
    }
}

nonisolated struct CarPlaySection: Hashable {
    /// How the rows of a section are laid out. Cars that cannot show a
    /// style show its rows as a plain list.
    enum Style: Hashable {
        /// One row per item.
        case list
        /// A single horizontal line of large artwork, as for recent items.
        case shelf
        /// Large artwork tiles wrapping over several lines.
        case tiles
        /// The Play and Shuffle rows of a detail list. A list that can
        /// show its `CarPlayListContent.header` shows them there instead.
        case playbackActions

        /// Whether a list that shows its header leaves these rows out.
        var isShownInHeader: Bool {
            switch self {
            case .playbackActions:
                true
            case .list, .shelf, .tiles:
                false
            }
        }
    }

    let header: String?
    var rows: [CarPlayRow]
    let style: Style

    init(header: String? = nil, rows: [CarPlayRow], style: Style = .list) {
        self.header = header
        self.rows = rows
        self.style = style
    }
}

/// The top of a list: the artwork and names of an album, a playlist or
/// the playing song, and buttons for what can be done with it.
nonisolated struct CarPlayListHeader: Hashable {
    struct Button: Hashable {
        let title: String
        let symbolName: String
        let action: CarPlayRowAction
    }

    let title: String
    let subtitle: String?
    let detail: String?
    let artwork: CarPlayArtwork
    let buttons: [Button]
}

nonisolated struct CarPlayListContent: Hashable {
    var title: String
    var sections: [CarPlaySection]
    /// Shown by the template when there are no rows.
    var emptyTitle: String?
    var emptySubtitle: String?
    var header: CarPlayListHeader?

    var rows: [CarPlayRow] {
        sections.flatMap(\.rows)
    }

    var isEmpty: Bool {
        sections.allSatisfy(\.rows.isEmpty)
    }
}

/// The pages of the CarPlay root list, in the order its tab strip shows
/// them.
nonisolated enum CarPlayRootTab: CaseIterable, Hashable {
    case nowPlaying
    case albums
    case songs
    case playlists

    /// The title on every tab of the strip. The strip shows symbols alone,
    /// like the car's tab bar, but CarPlay only promises to show a grid
    /// button whose title has a character, so it is a single space.
    static let stripTitle = " "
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
