//
//  TVAppContext.swift
//  MuseAmpTV
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import Kingfisher
import MuseAmpDatabaseKit
import UIKit

@MainActor
final class TVAppContext {
    struct PendingSessionAlert: Equatable {
        let title: String
        let message: String
    }

    let paths: LibraryPaths
    let libraryDatabase: MusicLibraryDatabase
    let playbackController: PlaybackController
    let lyricsService: LyricsService
    let syncTransferSession: SyncTransferSession
    let playlistSessionStore: TVPlaylistSessionStore
    let pairingCode: String
    let receiverHandshakeInfo: SyncReceiverHandshakeInfo

    var currentSessionManifest: TVPlaylistSessionManifest?
    private var pendingSessionAlert: PendingSessionAlert?
    private var lastUserInteractionDate: Date = .distantPast
    var isWithinUserInteractionWindow: Bool {
        Date().timeIntervalSince(lastUserInteractionDate) < 5.0
    }

    func recordUserInteraction() {
        lastUserInteractionDate = Date()
    }

    init(
        databaseManager: DatabaseManager,
        apiBaseURL: URL = AppPreferences.defaultAPIBaseURL,
    ) {
        let paths = databaseManager.paths
        self.paths = paths
        let apiClient = APIClient(baseURL: apiBaseURL)
        KingfisherManager.shared.defaultOptions += [.backgroundDecode]

        let metadataReader = EmbeddedMetadataReader()
        let libraryDatabase = MusicLibraryDatabase(databaseManager: databaseManager, paths: paths)
        self.libraryDatabase = libraryDatabase
        let lyricsCacheStore = databaseManager.lyricsCacheStore
        let playlistStore = PlaylistStore(database: libraryDatabase)
        playbackController = PlaybackController(
            database: libraryDatabase,
            metadataReader: metadataReader,
            paths: paths,
            playlistStore: playlistStore,
        )
        lyricsService = LyricsService(
            apiClient: apiClient,
            lyricsCacheStore: lyricsCacheStore,
            database: libraryDatabase,
        )
        let audioFileImporter = AudioFileImporter(
            paths: paths,
            database: libraryDatabase,
            metadataReader: metadataReader,
        )
        syncTransferSession = SyncTransferSession(
            paths: paths,
            libraryDatabase: libraryDatabase,
            lyricsCacheStore: lyricsCacheStore,
            audioFileImporter: audioFileImporter,
            apiClient: apiClient,
        )
        playlistSessionStore = TVPlaylistSessionStore(
            fileURL: paths.baseDirectory.appendingPathComponent("tv-playlist-session.json", isDirectory: false),
        )
        let pairingCode = SyncPasswordGenerator.generate()
        let bonjourToken = SyncBonjourIdentity.makeToken()
        let deviceName = UIDevice.current.name
        self.pairingCode = pairingCode
        receiverHandshakeInfo = SyncReceiverHandshakeInfo(
            serviceName: SyncBonjourIdentity.makeAdvertisedServiceName(baseName: deviceName, token: bonjourToken),
            deviceName: SyncBonjourIdentity.makeAdvertisedDeviceName(baseName: deviceName, token: bonjourToken),
            pairingCode: pairingCode,
        )
    }

    func allTracks() -> [AudioTrackRecord] {
        do {
            return try libraryDatabase.allTracks()
        } catch {
            AppLog.error(self, "allTracks failed: \(error)")
            return []
        }
    }

    func clearSessionLibrary() async {
        playbackController.stop()
        playbackController.persistPlaybackState()
        await syncTransferSession.stopAll()
        do {
            try await libraryDatabase.removeAllStoredSongs()
        } catch {
            AppLog.error(self, "clearSessionLibrary failed: \(error)")
        }
        playlistSessionStore.clear()
        currentSessionManifest = nil
    }

    func takePendingSessionAlert() -> PendingSessionAlert? {
        guard let pendingSessionAlert else {
            return nil
        }
        let trimmedMessage = pendingSessionAlert.message.trimmingCharacters(in: .whitespacesAndNewlines)
        self.pendingSessionAlert = nil
        guard !trimmedMessage.isEmpty else {
            return nil
        }
        return PendingSessionAlert(
            title: pendingSessionAlert.title,
            message: trimmedMessage,
        )
    }

    func setPendingSessionAlert(
        title: String,
        message: String,
    ) {
        pendingSessionAlert = PendingSessionAlert(title: title, message: message)
    }
}
