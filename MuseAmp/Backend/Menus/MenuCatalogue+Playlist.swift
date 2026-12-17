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
            // section of its own (plan §4.7), and after the playlist page's
            // Cover and Reorder Songs.
            group: .manage,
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
            title: { _, subject in
                MenuAction.deletablePlaylists(in: subject).count > 1
                    ? String(localized: "Delete Playlists")
                    : String(localized: "Delete Playlist")
            },
            shortTitle: String(localized: "Delete"),
            symbol: MenuAction.fixed("trash"),
            isDestructive: true,
            availability: { facts, request in
                // A selection deletes all but Liked Songs; Liked Songs
                // alone has nothing to delete (B6).
                guard case .selection(.playlists) = request.subject else {
                    return MenuAction.playlist(allowsLiked: false)(facts, request)
                }
                return MenuAction.deletablePlaylists(in: request.subject).isEmpty ? .hidden : .shown
            },
            confirmation: { facts, subject in
                let ids = MenuAction.deletablePlaylists(in: subject)
                let keepsLiked = subject.selection.map { $0.count > ids.count } ?? false
                let title = ids.count > 1 ? String(localized: "Delete Playlists") : String(localized: "Delete Playlist")
                let name = ids.first.flatMap(facts.playlist)?.name ?? ""
                let message = switch (ids.count > 1, keepsLiked) {
                case (false, false):
                    String(localized: "Delete \"\(name)\"? This cannot be undone.")
                case (false, true):
                    String(localized: "Delete \"\(name)\"? Liked Songs stays. This cannot be undone.")
                case (true, false):
                    String(localized: "Delete \(ids.count) playlists? This cannot be undone.")
                case (true, true):
                    String(localized: "Delete \(ids.count) playlists? Liked Songs stays. This cannot be undone.")
                }
                return MenuConfirmation(title: title, message: message, confirmTitle: title)
            },
            perform: { invocation in
                let ids = MenuAction.deletablePlaylists(in: invocation.subject)
                if case .selection = invocation.subject {
                    invocation.performer.deletePlaylists(ids)
                } else if let id = ids.first {
                    invocation.performer.deletePlaylist(id)
                }
            },
        ),
    ]
}

extension MenuAction {
    /// The playlists Delete Playlist removes: the one the menu is about, or
    /// every selected one, never Liked Songs (B6).
    static func deletablePlaylists(in subject: MenuSubject) -> [UUID] {
        let ids: [UUID] = switch subject {
        case let .playlist(id): [id]
        case let .selection(.playlists(ids)): ids
        default: []
        }
        return ids.filter { $0 != Playlist.likedSongsPlaylistID }
    }
}
