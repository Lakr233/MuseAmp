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
            readsListSongs: true,
            availability: { facts, request in
                switch request.subject {
                case .album:
                    return .shown
                case .artist:
                    // Its songs are read when a playlist is picked, unless
                    // the menu read them already: then an artist with none
                    // (a server artist in Search) has nothing to add.
                    guard facts.loaded.contains(.songs) else {
                        return .shown
                    }
                    return facts.listSongs.isEmpty ? .hidden : .shown
                case _ where request.subject.readsSongsAsFact:
                    return MenuAction.songList(facts, request)
                default:
                    return facts.songs(of: request.subject).isEmpty ? .hidden : .shown
                }
            },
            choices: { facts, request in
                // Every playlist but the one on screen (B3) and the ones
                // the menu is about (this replaces Merge Into…). A playlist
                // that holds the song already takes another copy (owner's
                // call: duplicates are allowed), so none is greyed out.
                var excluded = Set([request.place.playlistID, request.subject.playlistID].compactMap(\.self))
                if case let .selection(.playlists(ids)) = request.subject {
                    excluded.formUnion(ids)
                }
                let playlists = facts.playlists
                    .filter { !excluded.contains($0.id) }
                    .map { playlist in
                        MenuChoice(
                            title: playlist.name,
                            symbol: "music.note.list",
                            argument: .playlist(playlist.id),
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
                invocation.performer.addToPlaylist(MenuAction.songsToAdd(invocation), playlistID: playlistID)
            },
        ),
        MenuAction(
            id: .newPlaylist,
            group: .library,
            title: MenuAction.fixed(String(localized: "New Playlist…")),
            symbol: MenuAction.fixed("plus"),
            key: .command("n"),
            readsListSongs: true,
            availability: { _, _ in .shown },
            perform: { invocation in
                // File's New Playlist… (a page, no songs) only names the
                // new playlist.
                if case .page = invocation.subject {
                    invocation.performer.createPlaylist()
                    return
                }
                invocation.performer.addToNewPlaylist(
                    MenuAction.songsToAdd(invocation),
                    name: MenuAction.newPlaylistName(invocation.facts, invocation.subject),
                )
            },
        ),
        MenuAction(
            id: .saveAsPlaylist,
            group: .library,
            title: MenuAction.fixed(String(localized: "Save as Playlist")),
            symbol: MenuAction.fixed("plus.rectangle.on.folder"),
            readsListSongs: true,
            availability: { _, request in
                guard case .album = request.subject else {
                    return .hidden
                }
                return .shown
            },
            perform: { invocation in
                guard case let .album(album) = invocation.subject else { return }
                invocation.performer.saveAsPlaylist(MenuAction.songsToAdd(invocation), name: album.title)
            },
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
                guard request.subject.isSingleSong, songs.count == 1, let song = songs.first,
                      !facts.isDownloaded(song), song.albumID != nil
                else {
                    return .hidden
                }
                return facts.isOffline ? .disabled(subtitle: nil) : .shown
            },
            perform: { invocation in
                guard let song = invocation.songs.first else { return }
                await invocation.performer.download(song)
            },
        ),
        MenuAction(
            id: .downloadAll,
            group: .library,
            title: { facts, _ in
                facts.serverTracks?.isAllDownloaded == true
                    ? String(localized: "All Downloaded")
                    : String(localized: "Download All Songs")
            },
            symbol: { facts, _ in
                facts.serverTracks?.isAllDownloaded == true ? "checkmark.circle.fill" : "arrow.down.circle"
            },
            needs: [.serverTracks, .network],
            availability: { facts, request in
                // An album the server does not know (imported files) has
                // nothing to fetch; an empty playlist neither.
                switch request.subject {
                case .album, .playlist:
                    break
                default:
                    return .hidden
                }
                guard let tracks = facts.serverTracks, !tracks.songs.isEmpty else {
                    return .hidden
                }
                return tracks.isAllDownloaded || facts.isOffline ? .disabled(subtitle: nil) : .shown
            },
            perform: { invocation in
                guard let tracks = invocation.facts.serverTracks else { return }
                await invocation.performer.downloadAll(tracks.notDownloaded, album: invocation.subject.albumRef)
            },
        ),
    ]
}

extension MenuAction {
    /// Add to Playlist, New Playlist… and Save as Playlist on an album.
    static func addsAlbumTracks(_ id: MenuActionID) -> Bool {
        [.addToPlaylist, .newPlaylist, .saveAsPlaylist].contains(id)
    }

    /// What adding takes: an album means its whole track list, the
    /// server's when the server knows it (the list its page shows), so a
    /// partly downloaded album adds the same songs from a row, a shelf
    /// cover or its page. Without the server, the songs on this device
    /// (review-p3 L2). Anything else adds its own songs.
    static func songsToAdd(_ invocation: MenuInvocation) -> [SongRef] {
        if case .album = invocation.subject,
           let server = invocation.facts.serverTracks?.songs,
           !server.isEmpty
        {
            return server
        }
        return invocation.songs
    }
}
