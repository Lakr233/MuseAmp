//
//  TVAppContext+Session.swift
//  MuseAmpTV
//
//  Created by OpenAI on 2026/04/12.
//

import Foundation
import MuseAmpDatabaseKit
import MuseAmpPlayerKit

extension TVAppContext {
    var currentSessionDisplayName: String {
        currentSessionManifest?.playlistName ?? String(localized: "Transferred Playlist")
    }

    var currentSessionTrackCount: Int {
        currentSessionManifest?.expectedTrackCount ?? 0
    }

    func restoreSessionStateAtLaunch() async {
        switch playlistSessionStore.validate(database: libraryDatabase, paths: paths) {
        case .missing:
            currentSessionManifest = nil
            let strayTracks = allTracks()
            guard !strayTracks.isEmpty else {
                return
            }

            AppLog.warning(self, "restoreSessionStateAtLaunch clearing stray tracks count=\(strayTracks.count)")
            await clearSessionLibrary()

        case let .valid(manifest):
            currentSessionManifest = manifest
            let restored = await playbackController.restorePersistedPlaybackIfNeeded(allowAutoPlay: false)
            let didStartPlayback = restored ? true : await playCurrentSession()
            if didStartPlayback {
                playbackController.setRepeatMode(.queue)
            } else {
                setPendingSessionAlert(
                    title: String(localized: "Playback Failed"),
                    message: String(localized: "The transferred playlist is still available on Apple TV, but playback could not start automatically."),
                )
            }
            AppLog.info(
                self,
                "restoreSessionStateAtLaunch restored session id=\(manifest.sessionID) playlist='\(sanitizedLogText(manifest.playlistName))' playbackRestored=\(restored) playbackStarted=\(didStartPlayback)",
            )

        case let .invalid(message):
            setPendingSessionAlert(
                title: String(localized: "Playlist Unavailable"),
                message: message,
            )
            AppLog.warning(self, "restoreSessionStateAtLaunch invalid session message='\(sanitizedLogText(message))'")
            await clearSessionLibrary()
        }
    }

    @discardableResult
    func completeTransferredPlaylistSession(from manifest: SyncManifest) async -> Bool {
        func fail(title: String, message: String) async -> Bool {
            setPendingSessionAlert(title: title, message: message)
            await clearSessionLibrary()
            return false
        }

        guard let syncSession = manifest.session else {
            AppLog.error(self, "completeTransferredPlaylistSession missing manifest session metadata")
            return await fail(
                title: String(localized: "Transfer Failed"),
                message: String(localized: "The transferred playlist metadata was incomplete. Send it again from iPhone."),
            )
        }

        let localManifest = TVPlaylistSessionManifest(
            syncSession: syncSession,
            sourceDeviceName: manifest.deviceName,
        )
        playlistSessionStore.save(localManifest)

        switch playlistSessionStore.validate(database: libraryDatabase, paths: paths) {
        case .missing:
            AppLog.error(self, "completeTransferredPlaylistSession validation unexpectedly returned missing")
            return await fail(
                title: String(localized: "Transfer Failed"),
                message: String(localized: "The transferred playlist could not be saved on Apple TV. Send it again from iPhone."),
            )

        case let .invalid(message):
            AppLog.warning(self, "completeTransferredPlaylistSession validation failed message='\(sanitizedLogText(message))'")
            return await fail(
                title: String(localized: "Playlist Unavailable"),
                message: message,
            )

        case let .valid(validManifest):
            currentSessionManifest = validManifest
            if await !playCurrentSession() {
                AppLog.error(self, "completeTransferredPlaylistSession failed to start playback")
                setPendingSessionAlert(
                    title: String(localized: "Playback Failed"),
                    message: String(localized: "The transferred playlist was saved, but playback could not start."),
                )
            }
            return true
        }
    }

    @discardableResult
    func playCurrentSession(shuffle: Bool = false) async -> Bool {
        let tracks = currentSessionPlaybackTracks()
        guard !tracks.isEmpty else {
            AppLog.warning(self, "playCurrentSession ignored because there are no session tracks")
            return false
        }

        let started = await playbackController.play(
            tracks: tracks,
            source: .adHoc(name: currentSessionDisplayName),
            shuffle: shuffle,
        )
        if started {
            playbackController.setRepeatMode(.queue)
        }
        return started
    }

    func currentSessionPlaybackTracks() -> [PlaybackTrack] {
        guard let manifest = currentSessionManifest else {
            return []
        }

        let tracksByID = Dictionary(uniqueKeysWithValues: allTracks().map { ($0.trackID, $0) })
        let playbackTracks = manifest.orderedTrackIDs.enumerated().compactMap { index, trackID -> PlaybackTrack? in
            guard let track = tracksByID[trackID] else {
                AppLog.warning(self, "currentSessionPlaybackTracks missing trackID=\(trackID) index=\(index)")
                return nil
            }
            let artworkFileURL = paths.artworkCacheURL(for: trackID)
            let albumTitle = track.albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return PlaybackTrack(
                id: manifest.playbackItemIdentifier(forTrackID: trackID, index: index),
                title: track.title,
                artistName: track.artistName,
                albumName: albumTitle.isEmpty ? nil : albumTitle,
                albumID: track.albumID,
                artworkURL: FileManager.default.fileExists(atPath: artworkFileURL.path) ? artworkFileURL : nil,
                durationInSeconds: track.durationSeconds > 0 ? track.durationSeconds : nil,
                localFileURL: paths.absoluteAudioURL(for: track.relativePath),
            )
        }

        if playbackTracks.count != manifest.expectedTrackCount {
            AppLog.warning(
                self,
                "currentSessionPlaybackTracks count mismatch expected=\(manifest.expectedTrackCount) actual=\(playbackTracks.count)",
            )
        }

        return playbackTracks
    }
}
