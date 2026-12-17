//
//  MenuCatalogue+Copy.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

extension MenuCatalogue {
    static let copyActions: [MenuAction] = [
        MenuAction(
            id: .copy,
            group: .copy,
            title: MenuAction.fixed(String(localized: "Copy")),
            symbol: MenuAction.fixed("square.on.square"),
            availability: { facts, request in
                switch request.subject {
                case .album, .playlist:
                    .shown
                case .selection(.songs), .selection(.albums), .selection(.artists):
                    request.subject.selection?.isEmpty == false ? .shown : .hidden
                default:
                    MenuAction.oneSong(facts, request)
                }
            },
            choices: { facts, request in
                if let listChoices = MenuCatalogue.listCopyChoices(facts, request.subject) {
                    return listChoices
                }
                if let selection = request.subject.selection {
                    return MenuCatalogue.selectionCopyChoices(selection)
                }
                guard let song = facts.songs(of: request.subject).first else {
                    return []
                }
                // Names first, then the IDs the old Info submenu offered.
                var names = [
                    MenuChoice(
                        title: String(localized: "Song Name"),
                        subtitle: song.title,
                        symbol: "textformat",
                        argument: .text(song.title),
                    ),
                    MenuChoice(
                        title: String(localized: "Artist Name"),
                        subtitle: song.artistName,
                        symbol: "person.text.rectangle",
                        argument: .text(song.artistName),
                    ),
                ]
                if let albumTitle = song.albumTitle {
                    names.append(MenuChoice(
                        title: String(localized: "Album Name"),
                        subtitle: albumTitle,
                        symbol: "square.stack",
                        argument: .text(albumTitle),
                    ))
                }
                var ids = [
                    MenuChoice(
                        title: String(localized: "Song ID"),
                        subtitle: song.trackID,
                        symbol: "music.note",
                        argument: .text(song.trackID),
                    ),
                ]
                if let albumID = song.albumID {
                    ids.append(MenuChoice(
                        title: String(localized: "Album ID"),
                        subtitle: albumID,
                        symbol: "square.stack",
                        argument: .text(albumID),
                    ))
                }
                return [names, ids]
            },
            perform: { invocation in
                guard case let .text(text) = invocation.argument else { return }
                invocation.performer.copy(text)
            },
        ),
        MenuAction(
            id: .copySongNames,
            group: .copy,
            title: MenuAction.fixed(String(localized: "All Song Names")),
            symbol: MenuAction.fixed("music.note.list"),
            readsListSongs: true,
            availability: { _, request in
                switch request.subject {
                case .album, .artist, .playlist, .selection(.albums):
                    .shown
                default:
                    .hidden
                }
            },
            perform: { invocation in
                let names = invocation.songs.map(\.title)
                guard !names.isEmpty else { return }
                invocation.performer.copy(names.joined(separator: "\n"))
            },
        ),
        MenuAction(
            id: .copyArtistName,
            group: .copy,
            title: MenuAction.fixed(String(localized: "Copy Artist Name")),
            symbol: MenuAction.fixed("square.on.square"),
            availability: { _, request in
                guard case .artist = request.subject else {
                    return .hidden
                }
                return .shown
            },
            perform: { invocation in
                guard case let .artist(artist) = invocation.subject else { return }
                invocation.performer.copy(artist.menuName)
            },
        ),
        MenuAction(
            id: .copyLine,
            group: .copy,
            title: MenuAction.fixed(String(localized: "Copy Line")),
            symbol: MenuAction.fixed("square.on.square"),
            availability: { _, request in
                guard case .lyricLine = request.subject else {
                    return .hidden
                }
                return .shown
            },
            perform: { invocation in
                guard case let .lyricLine(line) = invocation.subject else { return }
                invocation.performer.copy(line.text)
            },
        ),
    ]

    /// Copy for a selection: the names, one per line (plan §4.8). All Song
    /// Names reads the albums' songs when picked.
    private static func selectionCopyChoices(_ selection: MenuSelection) -> [[MenuChoice]] {
        func names(_ title: String, _ symbol: String, _ values: [String]) -> MenuChoice {
            MenuChoice(
                title: title,
                subtitle: values.first,
                symbol: symbol,
                argument: .text(values.joined(separator: "\n")),
            )
        }
        switch selection {
        case let .songs(songs):
            return [[
                names(String(localized: "Song Names"), "textformat", songs.map(\.title)),
                names(String(localized: "Artist Names"), "person.text.rectangle", songs.map(\.artistName)),
            ]]
        case let .albums(albums):
            let allSongNames = MenuChoice(
                action: .copySongNames,
                title: String(localized: "All Song Names"),
                symbol: "music.note.list",
            )
            return [[
                names(String(localized: "Album Names"), "square.stack", albums.map(\.title)),
                names(String(localized: "Artist Names"), "person.text.rectangle", albums.map(\.artistName)),
                allSongNames,
            ]]
        case let .artists(artists):
            return [[names(String(localized: "Artist Names"), "person.text.rectangle", artists.map(\.menuName))]]
        case .playlists:
            return []
        }
    }

    /// Copy for an album or a playlist: names, then the album's ID. All
    /// Song Names reads the songs when picked.
    private static func listCopyChoices(_ facts: MenuFacts, _ subject: MenuSubject) -> [[MenuChoice]]? {
        let allSongNames = MenuChoice(
            action: .copySongNames,
            title: String(localized: "All Song Names"),
            symbol: "music.note.list",
        )
        switch subject {
        case let .album(album):
            var ids: [MenuChoice] = []
            if album.id.isKnownAlbumID {
                ids.append(MenuChoice(
                    title: String(localized: "Album ID"),
                    subtitle: album.id,
                    symbol: "square.stack",
                    argument: .text(album.id),
                ))
            }
            return [
                [
                    MenuChoice(
                        title: String(localized: "Album Name"),
                        subtitle: album.title,
                        symbol: "square.stack",
                        argument: .text(album.title),
                    ),
                    MenuChoice(
                        title: String(localized: "Artist Name"),
                        subtitle: album.artistName,
                        symbol: "person.text.rectangle",
                        argument: .text(album.artistName),
                    ),
                    allSongNames,
                ],
                ids,
            ]
        case let .playlist(id):
            guard let playlist = facts.playlist(id) else {
                return []
            }
            var names = [
                MenuChoice(
                    title: String(localized: "Playlist Name"),
                    subtitle: playlist.name,
                    symbol: "textformat",
                    argument: .text(playlist.name),
                ),
            ]
            if let first = facts.listSongs.first {
                var songNames = allSongNames
                songNames.subtitle = first.title
                names.append(songNames)
            }
            return [names]
        default:
            return nil
        }
    }
}
