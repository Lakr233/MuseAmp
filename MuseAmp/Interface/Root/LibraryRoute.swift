//
//  LibraryRoute.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import CoreGraphics
import Foundation

/// A page pushed above a section's root list, described by value so either
/// root layout can rebuild it. A fold or a size-class change rebuilds the
/// open pages from these values; view controllers never move to another
/// parent.
///
/// A new case needs its two halves in `LibraryRoute+Pages.swift`: reading
/// the value off a page in `route(of:)`, and building the page in
/// `makePage(for:environment:)`.
///
/// Show All under an artist's albums lists what the artist page below it
/// merged, so it has no value of its own: a fold returns to the artist
/// page.
nonisolated enum LibraryRoute: Equatable, Sendable {
    /// An album page, by the album ID, or by the song it was opened from
    /// while the album is still unknown. The reference carries what the
    /// page showed (title, artist, cover) as hints, so the rebuilt page has
    /// a header at once; its model reads the library and the catalog cache,
    /// so it needs no network. Two references to the same album are equal
    /// whatever their hints.
    case album(AlbumReference)
    /// An artist page, by the artist key, with the name it showed and the
    /// server ID it found as hints. Its model shows the library first, so
    /// it needs no network. Two references to the same artist are equal
    /// whatever their hints.
    case artist(ArtistReference)
    /// Show All under an artist's songs: the library's songs of that
    /// artist.
    case artistSongs(ArtistReference)
    case playlist(UUID)
    case downloads

    static func == (lhs: LibraryRoute, rhs: LibraryRoute) -> Bool {
        switch (lhs, rhs) {
        case let (.album(lhs), .album(rhs)):
            lhs == rhs
        case let (.artist(lhs), .artist(rhs)), let (.artistSongs(lhs), .artistSongs(rhs)):
            lhs.key == rhs.key
        case let (.playlist(lhs), .playlist(rhs)):
            lhs == rhs
        case (.downloads, .downloads):
            true
        default:
            false
        }
    }
}

/// How far a page was scrolled: the first row at the top of the visible
/// area and how much of it was scrolled past, so the same row stays on top
/// when the width changes; or, for a page without rows, the distance
/// scrolled from the top.
nonisolated enum ScrollPosition: Equatable, Sendable {
    case row(IndexPath, scrolledPast: CGFloat)
    case distanceFromTop(CGFloat)
}

nonisolated struct RoutedPage: Equatable, Sendable {
    var route: LibraryRoute
    var scroll: ScrollPosition?
}

/// One section's navigation: how far its root list was scrolled and the
/// pages above it, bottom first.
nonisolated struct SectionNavigationState: Equatable, Sendable {
    var rootScroll: ScrollPosition?
    var pages: [RoutedPage] = []
}

/// What both root layouts show, in the terms they share: the sections of
/// the tab layout. The sidebar's own entries map onto them. A sidebar
/// playlist is the Playlist section with that playlist's page on top, and
/// the Downloads entry is the Settings section with the Downloads page.
/// The tab layout has no Settings tab: it opens that section as the
/// Settings sheet over the tab it was showing, so it never describes the
/// Settings section itself.
nonisolated struct RootNavigationState: Equatable, Sendable {
    var selectedSection: RootDestination
    var sections: [RootDestination: SectionNavigationState] = [:]

    var selectedState: SectionNavigationState {
        sections[selectedSection] ?? SectionNavigationState()
    }

    /// What the tab layout opens as the Settings sheet over the tab it was
    /// showing: the Settings section, with Downloads when that was open,
    /// when it is the section on screen (LIBRARY_UI_DESIGN 2.3).
    var settingsSheetState: SectionNavigationState? {
        selectedSection == .settings ? selectedState : nil
    }
}

/// Where the sidebar layout shows a section of the tab layout.
nonisolated enum SidebarPlacement: Equatable, Sendable {
    /// A sidebar destination; `state.pages` go above its root list.
    case destination(RootDestination, SectionNavigationState)
    /// A sidebar playlist; `state.rootScroll` is the playlist page's own,
    /// `state.pages` go above it.
    case playlist(UUID, SectionNavigationState)
}

nonisolated extension RootNavigationState {
    /// The section a sidebar destination belongs to, with the state of
    /// what it shows.
    static func section(
        forSidebarDestination destination: RootDestination,
        rootScroll: ScrollPosition?,
        pages: [RoutedPage],
    ) -> (RootDestination, SectionNavigationState) {
        guard destination == .downloads else {
            return (destination, SectionNavigationState(rootScroll: rootScroll, pages: pages))
        }
        let downloads = RoutedPage(route: .downloads, scroll: rootScroll)
        return (.settings, SectionNavigationState(rootScroll: nil, pages: [downloads] + pages))
    }

    /// The Playlist section showing a sidebar playlist.
    static func section(
        forSidebarPlaylist playlistID: UUID,
        playlistScroll: ScrollPosition?,
        pages: [RoutedPage],
    ) -> (RootDestination, SectionNavigationState) {
        let playlist = RoutedPage(route: .playlist(playlistID), scroll: playlistScroll)
        return (.playlistList, SectionNavigationState(rootScroll: nil, pages: [playlist] + pages))
    }

    /// Where the sidebar layout shows a section: a playlist on top of the
    /// Playlist section opens as that sidebar playlist.
    static func sidebarPlacement(for section: RootDestination, state: SectionNavigationState) -> SidebarPlacement {
        switch (section, state.pages.first?.route) {
        case let (.playlistList, .playlist(playlistID)?):
            .playlist(playlistID, SectionNavigationState(
                rootScroll: state.pages.first?.scroll,
                pages: Array(state.pages.dropFirst()),
            ))
        default:
            .destination(section, state)
        }
    }
}
