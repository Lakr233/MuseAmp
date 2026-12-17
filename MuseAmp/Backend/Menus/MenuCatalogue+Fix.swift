//
//  MenuCatalogue+Fix.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

extension MenuCatalogue {
    static let fixActions: [MenuAction] = [
        MenuAction(
            id: .repairArtwork,
            group: .fix,
            title: MenuAction.fixed(String(localized: "Repair Album Artwork")),
            symbol: MenuAction.fixed("photo.badge.arrow.down"),
            needs: [.repairable],
            availability: { facts, request in
                // A downloaded song with a server ID can fetch its cover
                // again.
                let songs = facts.songs(of: request.subject)
                guard request.subject.isSingleSong, songs.count == 1, let song = songs.first else {
                    return .hidden
                }
                return facts.repairableTrackIDs.contains(song.trackID) ? .shown : .hidden
            },
            perform: { invocation in
                guard let song = invocation.songs.first else { return }
                invocation.performer.repairArtwork(song)
            },
        ),
    ]
}
