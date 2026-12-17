//
//  SongsViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

extension SongsViewController {
    func playSong(_ track: LibrarySongRow) async {
        await environment.playbackController.performPrimaryAction(
            on: track.playbackTrack(paths: environment.paths),
            in: { visiblePlaybackTracks() },
            source: .library,
        )
    }
}
