//
//  MenuCatalogue+GoTo.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

extension MenuCatalogue {
    static let goToActions: [MenuAction] = [
        MenuAction(
            id: .goToAlbum,
            group: .goTo,
            title: MenuAction.fixed(String(localized: "Go to Album")),
            symbol: MenuAction.fixed("square.stack"),
            availability: { facts, request in
                // A song whose album is not known yet still goes: the
                // album page finds its album from the song, as a tap on a
                // server song does.
                let songs = facts.songs(of: request.subject)
                guard request.subject.isSingleSong, songs.count == 1, let song = songs.first else {
                    return .hidden
                }
                // On its own album's page the song is there already.
                if request.place.albumID != nil,
                   song.albumID == nil || song.albumID == request.place.albumID
                {
                    return .hidden
                }
                return .shown
            },
            perform: { invocation in
                guard let song = invocation.songs.first else { return }
                invocation.performer.goToAlbum(song)
            },
        ),
        MenuAction(
            id: .goToArtist,
            group: .goTo,
            title: MenuAction.fixed(String(localized: "Go to Artist")),
            symbol: MenuAction.fixed(ArtistMenuProvider.symbol),
            needs: [.credits],
            availability: { facts, request in
                if case .album = request.subject {
                    return .shown
                }
                return MenuAction.oneSong(facts, request)
            },
            choices: { facts, request in
                // Main performers, then guests (`ArtistMenuProvider`); an
                // album's owners. Not the artist whose page this is, and
                // never "Various Artists" (so a compilation has none).
                let pageArtistKey = request.place.artistKey
                var seen: Set<String> = []
                let choices = facts.artists(of: request.subject).compactMap { artist -> MenuChoice? in
                    guard artist.key != pageArtistKey,
                          ArtistIdentity.kind(forKey: artist.key) == .artist,
                          seen.insert(artist.key).inserted
                    else {
                        return nil
                    }
                    return MenuChoice(
                        title: artist.name,
                        symbol: ArtistMenuProvider.symbol,
                        argument: .artist(artist),
                    )
                }
                return [choices]
            },
            collapsesSingleChoice: true,
            perform: { invocation in
                guard case let .artist(artist) = invocation.argument else { return }
                invocation.performer.goToArtist(artist)
            },
        ),
        MenuAction(
            id: .showLyrics,
            group: .goTo,
            title: MenuAction.fixed(String(localized: "Show Lyrics")),
            symbol: MenuAction.fixed("quote.bubble"),
            availability: { _, request in
                request.place.showsPlayingSong ? .shown : .hidden
            },
            perform: { $0.performer.showLyrics() },
        ),
        MenuAction(
            id: .showQueue,
            group: .goTo,
            title: MenuAction.fixed(String(localized: "Show Playback Queue")),
            symbol: MenuAction.fixed("list.bullet"),
            availability: { _, request in
                request.place.showsPlayingSong ? .shown : .hidden
            },
            perform: { $0.performer.showQueue() },
        ),
    ]
}
