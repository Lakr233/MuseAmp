//
//  MenuCatalogue+Page.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

// The items only a page's top-right "…" offers (plan §5): what the old "+"
// did, the page's order, Select mode, Refresh, the playlist page's cover
// and Reorder mode, the Downloads controls, and the recent searches.

extension MenuCatalogue {
    /// Random playlist sizes, unchanged (plan §11).
    static let randomPlaylistSizes = [16, 25, 36, 64]

    /// The most downloads at once Concurrent Downloads offers.
    static let maxConcurrentDownloads = 8

    static let pageActions: [MenuAction] = createActions + manageActions + downloadsActions + searchActions

    // MARK: Create

    private static let createActions: [MenuAction] = [
        MenuAction(
            id: .importSongs,
            group: .create,
            title: MenuAction.fixed(String(localized: "Import Songs…")),
            symbol: MenuAction.fixed("plus"),
            key: .command("o"),
            availability: { _, request in
                // Not on one artist's songs: what is imported may be
                // anyone's.
                switch request.subject {
                case .page(.albums), .page(.artists), .page(.songs(artistKey: nil)):
                    .shown
                default:
                    .hidden
                }
            },
            perform: { $0.performer.importSongs() },
        ),
        MenuAction(
            id: .newRandomPlaylist,
            // Beside New Playlist…, in the Playlists "…" (plan §5).
            group: .library,
            title: MenuAction.fixed(String(localized: "New Random Playlist")),
            symbol: MenuAction.fixed("shuffle"),
            availability: MenuAction.onPage(.playlists),
            choices: { _, _ in
                [MenuCatalogue.randomPlaylistSizes.map { count in
                    MenuChoice(
                        title: String(localized: "\(count) Songs"),
                        symbol: "music.note.list",
                        argument: .number(count),
                    )
                }]
            },
            perform: { invocation in
                guard case let .number(count) = invocation.argument else { return }
                invocation.performer.newRandomPlaylist(count: count)
            },
        ),
        MenuAction(
            id: .importPlaylist,
            group: .library,
            title: MenuAction.fixed(String(localized: "Import Playlist…")),
            symbol: MenuAction.fixed("square.and.arrow.down"),
            availability: MenuAction.onPage(.playlists),
            perform: { $0.performer.importPlaylist() },
        ),
    ]

    // MARK: Manage

    private static let manageActions: [MenuAction] = [
        MenuAction(
            id: .sort,
            group: .manage,
            title: MenuAction.fixed(String(localized: "Sort By")),
            symbol: MenuAction.fixed("arrow.up.arrow.down"),
            availability: { facts, request in
                guard case .page = request.subject, !facts.page.sortOptions.isEmpty else {
                    return .hidden
                }
                return .shown
            },
            choices: { facts, _ in
                [facts.page.sortOptions.map { option in
                    MenuChoice(
                        title: option.title,
                        symbol: option.symbol,
                        argument: .page(.sort(option.id)),
                        isSelected: option.id == facts.page.sortOptionID,
                    )
                }]
            },
            perform: { invocation in
                guard case let .page(command) = invocation.argument else { return }
                invocation.performer.pageCommand(command)
            },
        ),
        MenuAction(
            id: .select,
            group: .manage,
            title: MenuAction.fixed(String(localized: "Select")),
            symbol: MenuAction.fixed("checkmark.circle"),
            availability: { facts, request in
                switch request.subject {
                case .page(.albums), .page(.artists), .page(.songs), .page(.playlists):
                    facts.page.itemCount > 0 ? .shown : .hidden
                case .album where MenuAction.isAlbumPage(request):
                    facts.page.itemCount > 0 ? .shown : .hidden
                default:
                    .hidden
                }
            },
            perform: { $0.performer.pageCommand(.select) },
        ),
        MenuAction(
            id: .selectAll,
            group: .manage,
            title: MenuAction.fixed(String(localized: "Select All")),
            symbol: MenuAction.fixed("checkmark.circle"),
            key: .command("a"),
            availability: { facts, request in
                // Nothing selected, or a selection nothing applies to
                // (Liked Songs alone, empty): Select All, never an empty
                // menu.
                guard let selection = request.subject.selection, selection.count < facts.page.itemCount else {
                    return .hidden
                }
                return .shown
            },
            perform: { $0.performer.pageCommand(.selectAll) },
        ),
        MenuAction(
            id: .refresh,
            group: .manage,
            title: MenuAction.fixed(String(localized: "Refresh")),
            symbol: MenuAction.fixed("arrow.clockwise"),
            availability: { facts, request in
                switch request.subject {
                case .page(.albums), .page(.songs(artistKey: nil)):
                    return .shown
                case .playlist:
                    // The playlist page asks the server for its songs again.
                    guard MenuAction.isPlaylistPage(request), !facts.listSongs.isEmpty else {
                        return .hidden
                    }
                    return facts.isOffline ? .disabled(subtitle: nil) : .shown
                default:
                    return .hidden
                }
            },
            perform: { invocation in
                if let id = invocation.subject.playlistID {
                    invocation.performer.refreshPlaylist(id)
                } else {
                    invocation.performer.refreshLibrary()
                }
            },
        ),
        MenuAction(
            id: .cover,
            group: .manage,
            title: MenuAction.fixed(String(localized: "Cover")),
            symbol: MenuAction.fixed("photo.stack"),
            availability: { _, request in
                MenuAction.isPlaylistPage(request) ? .shown : .hidden
            },
            choices: { facts, _ in
                var choices = [
                    MenuChoice(
                        title: String(localized: "Show Cover"),
                        symbol: "photo.on.rectangle",
                        argument: .page(.showCover),
                        isDisabled: !facts.page.hasCover,
                    ),
                    MenuChoice(
                        title: String(localized: "Change Cover…"),
                        symbol: "photo",
                        argument: .page(.changeCover),
                    ),
                ]
                if facts.page.canRegenerateCover {
                    choices.append(MenuChoice(
                        title: String(localized: "Regenerate Cover"),
                        symbol: "arrow.triangle.2.circlepath",
                        argument: .page(.regenerateCover),
                    ))
                }
                return [choices]
            },
            perform: { invocation in
                guard case let .page(command) = invocation.argument else { return }
                invocation.performer.pageCommand(command)
            },
        ),
        MenuAction(
            id: .reorder,
            group: .manage,
            title: { facts, _ in
                facts.page.isReordering ? String(localized: "Done") : String(localized: "Reorder Songs")
            },
            symbol: { facts, _ in
                facts.page.isReordering ? "checkmark" : "line.3.horizontal"
            },
            availability: { facts, request in
                guard MenuAction.isPlaylistPage(request) else {
                    return .hidden
                }
                return facts.listSongs.count > 1 || facts.page.isReordering ? .shown : .hidden
            },
            perform: { $0.performer.pageCommand(.toggleReorder) },
        ),
    ]

    // MARK: Downloads

    private static let downloadsActions: [MenuAction] = [
        MenuAction(
            id: .pauseAllDownloads,
            group: .manage,
            title: { facts, _ in
                facts.downloads.isPausedAll ? String(localized: "Resume All") : String(localized: "Pause All")
            },
            symbol: { facts, _ in
                facts.downloads.isPausedAll ? "play" : "pause"
            },
            availability: { facts, request in
                guard request.subject == .page(.downloads) else {
                    return .hidden
                }
                return facts.downloads.activeCount > 0 ? .shown : .hidden
            },
            perform: { invocation in
                invocation.performer.pauseAllDownloads(!invocation.facts.downloads.isPausedAll)
            },
        ),
        MenuAction(
            id: .allowCellularForAll,
            group: .manage,
            title: MenuAction.fixed(String(localized: "Download All Using Cellular")),
            symbol: MenuAction.fixed("antenna.radiowaves.left.and.right"),
            availability: { facts, request in
                guard request.subject == .page(.downloads) else {
                    return .hidden
                }
                return facts.downloads.waitingForCellularCount > 0 ? .shown : .hidden
            },
            perform: { $0.performer.allowCellularForAllDownloads() },
        ),
        MenuAction(
            id: .retryFailedDownloads,
            group: .manage,
            title: MenuAction.fixed(String(localized: "Retry Failed")),
            symbol: MenuAction.fixed("arrow.clockwise"),
            availability: { facts, request in
                guard request.subject == .page(.downloads) else {
                    return .hidden
                }
                return facts.downloads.failedCount > 0 ? .shown : .hidden
            },
            perform: { $0.performer.retryFailedDownloads() },
        ),
        MenuAction(
            id: .concurrentDownloads,
            group: .manage,
            title: MenuAction.fixed(String(localized: "Concurrent Downloads")),
            symbol: MenuAction.fixed("slider.horizontal.3"),
            availability: MenuAction.onPage(.downloads),
            choices: { facts, _ in
                [(1 ... MenuCatalogue.maxConcurrentDownloads).map { count in
                    MenuChoice(
                        title: "\(count)",
                        symbol: "arrow.down.circle",
                        argument: .number(count),
                        isSelected: count == facts.downloads.concurrentDownloads,
                    )
                }]
            },
            perform: { invocation in
                guard case let .number(count) = invocation.argument else { return }
                invocation.performer.setConcurrentDownloads(count)
            },
        ),
        MenuAction(
            id: .cancelAllDownloads,
            group: .remove,
            title: MenuAction.fixed(String(localized: "Cancel All Downloads")),
            // Never swiped: the page's "…" holds it.
            shortTitle: String(localized: "Cancel"),
            symbol: MenuAction.fixed("xmark.circle"),
            isDestructive: true,
            availability: { facts, request in
                guard request.subject == .page(.downloads) else {
                    return .hidden
                }
                return facts.downloads.taskCount > 0 ? .shown : .hidden
            },
            confirmation: { facts, _ in
                // B8: it used to clear the list without asking.
                let count = facts.downloads.taskCount
                return MenuConfirmation(
                    title: String(localized: "Cancel All Downloads"),
                    message: count == 1
                        ? String(localized: "Cancel the download in the list? Songs already downloaded stay.")
                        : String(localized: "Cancel all \(count) downloads in the list? Songs already downloaded stay."),
                    confirmTitle: String(localized: "Cancel All Downloads"),
                )
            },
            perform: { $0.performer.cancelAllDownloads() },
        ),
    ]

    // MARK: Search

    private static let searchActions: [MenuAction] = [
        MenuAction(
            id: .removeSearch,
            group: .remove,
            title: MenuAction.fixed(String(localized: "Remove")),
            shortTitle: String(localized: "Remove"),
            symbol: MenuAction.fixed("xmark"),
            isDestructive: true,
            availability: { _, request in
                guard case .searchHistory = request.subject else {
                    return .hidden
                }
                return .shown
            },
            perform: { invocation in
                guard case let .searchHistory(query) = invocation.subject else { return }
                invocation.performer.removeSearch(query)
            },
        ),
        MenuAction(
            id: .clearSearches,
            group: .remove,
            title: MenuAction.fixed(String(localized: "Clear")),
            symbol: MenuAction.fixed("xmark.circle"),
            // The header that holds it shows only with recent searches.
            availability: MenuAction.onPage(.search),
            confirmation: { _, _ in
                MenuConfirmation(
                    title: String(localized: "Clear Recent Searches"),
                    message: String(localized: "Clear all recent searches?"),
                    confirmTitle: String(localized: "Clear"),
                    isDestructive: false,
                )
            },
            perform: { $0.performer.clearSearches() },
        ),
    ]
}

extension MenuAction {
    /// Shown on that page's "…" only.
    static func onPage(_ page: MenuPage) -> Rule {
        { _, request in
            request.subject == .page(page) ? .shown : .hidden
        }
    }

    /// The playlist page's own "…": its playlist's menu plus Cover,
    /// Reorder Songs and Refresh (plan §5).
    static func isPlaylistPage(_ request: MenuRequest) -> Bool {
        guard request.surface == .pageButton, let id = request.subject.playlistID else {
            return false
        }
        return request.place.playlistID == id
    }

    /// The album page's own "…": its album's menu plus Select.
    static func isAlbumPage(_ request: MenuRequest) -> Bool {
        guard request.surface == .pageButton, case let .album(album) = request.subject else {
            return false
        }
        return request.place.albumID == album.id
    }
}
