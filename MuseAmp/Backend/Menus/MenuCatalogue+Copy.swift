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
            availability: MenuAction.oneSong,
            choices: { facts, request in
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
}
