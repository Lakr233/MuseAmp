//
//  DownloadIntents.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents

// Downloads run only while the app runs (no background URLSession), so
// these open the app and then show the page that lists the downloads.

/// Downloads the songs of a playlist that are not on this device yet.
@available(iOS 17.0, *)
struct DownloadPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "Download Playlist"
    static let description = IntentDescription("Downloads the songs of a playlist that are not on this device yet.")
    static let openAppWhenRun = true

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes {
        .foreground
    }

    @Parameter(title: "Playlist")
    var playlist: PlaylistEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Download \(\.$playlist)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await IntentDownloadActions.load().downloadPlaylist(id: playlist.id)
        AppDelegate.intentRoutes.open(.playlist(playlist.id))
        return .result(dialog: outcome.dialog)
    }
}

/// Downloads the songs of an album that are not on this device yet.
@available(iOS 17.0, *)
struct DownloadAlbumIntent: AppIntent {
    static let title: LocalizedStringResource = "Download Album"
    static let description = IntentDescription("Downloads the songs of an album that are not on this device yet.")
    static let openAppWhenRun = true

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes {
        .foreground
    }

    @Parameter(title: "Album")
    var album: AlbumEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Download \(\.$album)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await IntentDownloadActions.load().downloadAlbum(id: album.id)
        AppDelegate.intentRoutes.open(.album(id: album.id, title: album.title, artistName: album.artistName))
        return .result(dialog: outcome.dialog)
    }
}

@available(iOS 17.0, *)
extension IntentDownloadActions.Outcome {
    var dialog: IntentDialog {
        switch self {
        case let .started(count):
            count == 1 ? "Downloading 1 song." : "Downloading \(count) songs."
        case let .waitingForWiFi(count):
            count == 1 ? "1 song will download on Wi-Fi." : "\(count) songs will download on Wi-Fi."
        }
    }
}
