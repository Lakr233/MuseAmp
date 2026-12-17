//
//  OpenLibraryIntents.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import AppIntents

// What a tap on a Spotlight result runs: the system picks the OpenIntent
// whose target is the result's entity type. Each is a Shortcuts action
// too. OpenIntent opens the app; iOS 26 asks for `supportedModes`.

/// Opens a playlist's page.
@available(iOS 17.0, *)
struct OpenPlaylistIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Playlist"
    static let description = IntentDescription("Opens a playlist in Muse Amp.")

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes {
        .foreground
    }

    @Parameter(title: "Playlist")
    var target: PlaylistEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$target)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.intentRoutes.open(.playlist(target.id))
        return .result()
    }
}

/// Opens an album's page.
@available(iOS 17.0, *)
struct OpenAlbumIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Album"
    static let description = IntentDescription("Opens an album in Muse Amp.")

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes {
        .foreground
    }

    @Parameter(title: "Album")
    var target: AlbumEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$target)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.intentRoutes.open(.album(id: target.id, title: target.title, artistName: target.artistName))
        return .result()
    }
}

/// Opens an artist's page.
@available(iOS 17.0, *)
struct OpenArtistIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Artist"
    static let description = IntentDescription("Opens an artist in Muse Amp.")

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes {
        .foreground
    }

    @Parameter(title: "Artist")
    var target: ArtistEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$target)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.intentRoutes.open(.artist(key: target.id, name: target.name))
        return .result()
    }
}
