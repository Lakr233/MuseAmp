//
//  MenuCatalogue+Share.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

extension MenuCatalogue {
    static let shareActions: [MenuAction] = [
        MenuAction(
            id: .export,
            group: .share,
            title: MenuAction.fixed(String(localized: "Export")),
            symbol: MenuAction.fixed("square.and.arrow.up"),
            needs: [.downloaded],
            readsListSongs: true,
            availability: hasLocalFile,
            perform: { invocation in
                invocation.performer.exportSongs(MenuAction.localSongs(invocation))
            },
        ),
        MenuAction(
            id: .exportLyrics,
            group: .share,
            title: MenuAction.fixed(String(localized: "Export Lyrics")),
            symbol: MenuAction.fixed("text.quote"),
            needs: [.downloaded],
            readsListSongs: true,
            availability: hasLocalFile,
            perform: { invocation in
                invocation.performer.exportLyrics(MenuAction.localSongs(invocation))
            },
        ),
        MenuAction(
            id: .reloadLyrics,
            group: .share,
            title: MenuAction.fixed(String(localized: "Reload Lyrics")),
            symbol: MenuAction.fixed("arrow.clockwise"),
            needs: [.downloaded],
            // A song without a file would only fill a cache nothing shows
            // until it is downloaded, and a download fetches its lyrics
            // (review L7).
            availability: { facts, request in
                MenuAction.oneSong(facts, request) == .shown ? hasLocalFile(facts, request) : .hidden
            },
            perform: { invocation in
                guard let song = invocation.songs.first else { return }
                invocation.performer.reloadLyrics(song)
            },
        ),
    ]

    /// Export needs a file on this device (B5). A library album has its
    /// files (its songs are read when picked); a server album has none.
    private static func hasLocalFile(_ facts: MenuFacts, _ request: MenuRequest) -> MenuAvailability {
        switch request.subject {
        case let .album(album):
            album.origin == .library ? .shown : .hidden
        case .artist, .playlist:
            .hidden
        case let .selection(.songs(songs)):
            // Rows of the library carry their file. Nothing is read per
            // song until Export is picked.
            MenuAction.libraryRows(songs).isEmpty ? .hidden : .shown
        case .selection(.albums):
            request.subject.selection?.isEmpty == false ? .shown : .hidden
        case .selection:
            .hidden
        default:
            facts.songs(of: request.subject).contains(where: facts.isDownloaded) ? .shown : .hidden
        }
    }
}

extension MenuAction {
    /// The songs Export and Delete from Library act on: a selection's are
    /// library rows, every one of them (a missing file still has a row to
    /// remove); otherwise those with a file here.
    static func localSongs(_ invocation: MenuInvocation) -> [SongRef] {
        switch invocation.subject {
        case let .selection(.songs(songs)):
            libraryRows(songs)
        case .selection:
            invocation.songs
        default:
            invocation.songs.filter(invocation.facts.isDownloaded)
        }
    }
}
