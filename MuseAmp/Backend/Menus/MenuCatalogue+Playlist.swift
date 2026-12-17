//
//  MenuCatalogue+Playlist.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

/// What only a playlist offers: share, rename, duplicate, tidy, clear and
/// delete (plan §4.7). Liked Songs gets all but Rename and Delete.
extension MenuCatalogue {
    static let playlistActions: [MenuAction] = [
        MenuAction(
            id: .sharePlaylist,
            group: .share,
            title: MenuAction.fixed(String(localized: "Share Playlist")),
            symbol: MenuAction.fixed("square.and.arrow.up"),
            availability: MenuAction.playlist(allowsLiked: true),
            perform: { invocation in
                guard let id = invocation.subject.playlistID else { return }
                invocation.performer.sharePlaylist(id)
            },
        ),
        MenuAction(
            id: .renamePlaylist,
            group: .share,
            title: MenuAction.fixed(String(localized: "Rename…")),
            symbol: MenuAction.fixed("pencil"),
            availability: MenuAction.playlist(allowsLiked: false),
            perform: { invocation in
                guard let id = invocation.subject.playlistID else { return }
                invocation.performer.renamePlaylist(id)
            },
        ),
        MenuAction(
            id: .duplicatePlaylist,
            group: .share,
            title: MenuAction.fixed(String(localized: "Duplicate")),
            symbol: MenuAction.fixed("plus.square.on.square"),
            availability: MenuAction.playlist(allowsLiked: true),
            perform: { invocation in
                guard let id = invocation.subject.playlistID else { return }
                invocation.performer.duplicatePlaylist(id)
            },
        ),
        MenuAction(
            id: .removeDuplicates,
            // Tidies the playlist: after Share, Rename and Duplicate, in a
            // section of its own (plan §4.7).
            group: .share,
            title: MenuAction.fixed(String(localized: "Remove Duplicates")),
            symbol: MenuAction.fixed("rectangle.stack.badge.minus"),
            needs: [.songs],
            availability: { facts, request in
                guard request.subject.playlistID != nil else {
                    return .hidden
                }
                return facts.duplicateCount > 0 ? .shown : .hidden
            },
            confirmation: { facts, subject in
                let name = subject.playlistID.flatMap(facts.playlist)?.name ?? ""
                return MenuConfirmation(
                    title: String(localized: "Remove Duplicates"),
                    message: String(localized: "Remove \(facts.duplicateCount) duplicate songs from \"\(name)\"? The first added copy of each song is kept."),
                    confirmTitle: String(localized: "Remove Duplicates"),
                )
            },
            perform: { invocation in
                guard let id = invocation.subject.playlistID else { return }
                invocation.performer.removeDuplicates(in: id)
            },
        ),
        MenuAction(
            id: .clearPlaylist,
            group: .remove,
            title: MenuAction.fixed(String(localized: "Clear Playlist")),
            shortTitle: String(localized: "Clear"),
            symbol: MenuAction.fixed("xmark.circle"),
            isDestructive: true,
            needs: [.songs],
            availability: { facts, request in
                guard request.subject.playlistID != nil else {
                    return .hidden
                }
                return facts.listSongs.isEmpty ? .hidden : .shown
            },
            confirmation: { facts, subject in
                let name = subject.playlistID.flatMap(facts.playlist)?.name ?? ""
                return MenuConfirmation(
                    title: String(localized: "Clear Playlist"),
                    message: String(localized: "Remove all songs from \"\(name)\"? This cannot be undone."),
                    confirmTitle: String(localized: "Clear Playlist"),
                )
            },
            perform: { invocation in
                guard let id = invocation.subject.playlistID else { return }
                invocation.performer.clearPlaylist(id)
            },
        ),
        MenuAction(
            id: .deletePlaylist,
            group: .remove,
            title: MenuAction.fixed(String(localized: "Delete Playlist")),
            shortTitle: String(localized: "Delete"),
            symbol: MenuAction.fixed("trash"),
            isDestructive: true,
            availability: MenuAction.playlist(allowsLiked: false),
            confirmation: { facts, subject in
                let name = subject.playlistID.flatMap(facts.playlist)?.name ?? ""
                return MenuConfirmation(
                    title: String(localized: "Delete Playlist"),
                    message: String(localized: "Delete \"\(name)\"? This cannot be undone."),
                    confirmTitle: String(localized: "Delete Playlist"),
                )
            },
            perform: { invocation in
                guard let id = invocation.subject.playlistID else { return }
                invocation.performer.deletePlaylist(id)
            },
        ),
    ]
}
