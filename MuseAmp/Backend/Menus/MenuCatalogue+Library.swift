//
//  MenuCatalogue+Library.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

extension MenuCatalogue {
    static let libraryActions: [MenuAction] = [
        MenuAction(
            id: .addToPlaylist,
            group: .library,
            title: MenuAction.fixed(String(localized: "Add to Playlist")),
            symbol: MenuAction.fixed("text.badge.plus"),
            needs: [.playlists],
            availability: { facts, request in
                facts.songs(of: request.subject).isEmpty ? .hidden : .shown
            },
            choices: { facts, request in
                let trackIDs = Set(facts.songs(of: request.subject).map(\.trackID))
                // Every playlist but the one on screen (B3). One that holds
                // every chosen song already is shown, disabled, as Added.
                let playlists = facts.playlists
                    .filter { $0.id != request.place.playlistID }
                    .map { playlist in
                        let holdsAll = !trackIDs.isEmpty && trackIDs.isSubset(of: playlist.heldTrackIDs)
                        return MenuChoice(
                            title: playlist.name,
                            subtitle: holdsAll ? String(localized: "Added") : nil,
                            symbol: "music.note.list",
                            argument: .playlist(playlist.id),
                            isDisabled: holdsAll,
                        )
                    }
                let newPlaylist = MenuCatalogue.action(.newPlaylist)
                let create = MenuChoice(
                    action: .newPlaylist,
                    title: newPlaylist.title(facts, request.subject),
                    symbol: newPlaylist.symbol(facts, request.subject),
                )
                return [playlists, [create]]
            },
            perform: { invocation in
                guard case let .playlist(playlistID) = invocation.argument else { return }
                invocation.performer.addToPlaylist(invocation.songs, playlistID: playlistID)
            },
        ),
        MenuAction(
            id: .newPlaylist,
            group: .library,
            title: MenuAction.fixed(String(localized: "New Playlist…")),
            symbol: MenuAction.fixed("plus"),
            availability: { _, _ in .shown },
            perform: { $0.performer.addToNewPlaylist($0.songs) },
        ),
        MenuAction(
            id: .download,
            group: .library,
            title: MenuAction.fixed(String(localized: "Download")),
            symbol: MenuAction.fixed("arrow.down.circle"),
            needs: [.downloaded, .network],
            availability: { facts, request in
                let songs = facts.songs(of: request.subject)
                // A download is asked for by album, so a song without one
                // cannot be fetched.
                guard songs.count == 1, let song = songs.first,
                      !facts.isDownloaded(song), song.albumID != nil
                else {
                    return .hidden
                }
                return facts.isOffline ? .disabled(subtitle: nil) : .shown
            },
            perform: { invocation in
                guard let song = invocation.songs.first else { return }
                invocation.performer.download(song)
            },
        ),
    ]
}
