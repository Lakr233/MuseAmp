//
//  AppShortcutsTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import Testing

/// The App Shortcuts as the system reads them (the app's
/// Metadata.appintents), and the Open actions a Spotlight tap runs.
/// Spotlight lists a result per library item for each phrase that names
/// an entity, and a tap runs that phrase's shortcut, so only the Open
/// shortcuts name playlists, albums and artists.
@MainActor
struct AppShortcutsTests {
    private struct Shortcut: CustomStringConvertible {
        let intent: String
        let phrases: [String]

        var description: String {
            "\(intent) \(phrases)"
        }
    }

    private static let expected: [(intent: String, phrases: [String])] = [
        ("OpenPlaylistIntent", [
            "Open the playlist ${target} in ${applicationName}",
            "Open a playlist in ${applicationName}",
        ]),
        ("OpenAlbumIntent", [
            "Open the album ${target} in ${applicationName}",
            "Open an album in ${applicationName}",
        ]),
        ("OpenArtistIntent", [
            "Open the artist ${target} in ${applicationName}",
            "Open an artist in ${applicationName}",
        ]),
        ("PlayPlaylistIntent", ["Play a playlist in ${applicationName}"]),
        ("ShuffleLikedSongsIntent", [
            "Shuffle my liked songs in ${applicationName}",
            "Shuffle Liked Songs in ${applicationName}",
        ]),
        ("PlayAlbumIntent", ["Play an album in ${applicationName}"]),
        ("PlayArtistIntent", ["Play an artist in ${applicationName}"]),
        ("PlaySongIntent", [
            "Play the song ${song} in ${applicationName}",
            "Play a song in ${applicationName}",
        ]),
        ("AddCurrentSongToPlaylistIntent", ["Add this song to a playlist in ${applicationName}"]),
        ("TogglePlaybackIntent", ["Play or pause ${applicationName}"]),
    ]

    private static func shortcuts() throws -> [Shortcut] {
        let url = try #require(Bundle.main.url(
            forResource: "extract",
            withExtension: "actionsdata",
            subdirectory: "Metadata.appintents",
        ))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let list = try #require(root["autoShortcuts"] as? [[String: Any]])
        return try list.map { item in
            let intent = try #require(item["actionIdentifier"] as? String)
            let templates = try #require(item["phraseTemplates"] as? [[String: Any]])
            return Shortcut(intent: intent, phrases: templates.compactMap { $0["key"] as? String })
        }
    }

    /// The `${name}` placeholders in a phrase, `${applicationName}` too.
    private static func placeholders(_ phrase: String) -> Set<String> {
        var names = Set<String>()
        var rest = phrase[...]
        while let start = rest.range(of: "${"), let end = rest[start.upperBound...].firstIndex(of: "}") {
            names.insert(String(rest[start.upperBound ..< end]))
            rest = rest[rest.index(after: end)...]
        }
        return names
    }

    @Test
    func `Open Playlist, Album and Artist come first and there are ten at most`() throws {
        let shortcuts = try Self.shortcuts()

        #expect(shortcuts.map(\.intent) == Self.expected.map(\.intent))
        #expect(shortcuts.count <= 10)
    }

    @Test
    func `the phrases are the expected ones in order`() throws {
        let shortcuts = try Self.shortcuts()
        try #require(shortcuts.count == Self.expected.count)

        for (shortcut, expected) in zip(shortcuts, Self.expected) {
            #expect(shortcut.phrases == expected.phrases, "\(shortcut.intent)")
        }
    }

    @Test
    func `only the Open shortcuts name a playlist, an album or an artist`() throws {
        for shortcut in try Self.shortcuts() {
            for phrase in shortcut.phrases {
                #expect(phrase.contains("${applicationName}"), "\(phrase)")
                let named = Self.placeholders(phrase).subtracting(["applicationName"])
                switch shortcut.intent {
                case "OpenPlaylistIntent", "OpenAlbumIntent", "OpenArtistIntent":
                    #expect(named.isSubset(of: ["target"]), "\(phrase)")
                case "PlaySongIntent":
                    #expect(named.isSubset(of: ["song"]), "\(phrase)")
                default:
                    // Add to Playlist, Play Playlist, Album and Artist ask
                    // which item instead: a Spotlight tap never runs them.
                    #expect(named.isEmpty, "\(shortcut.intent): \(phrase)")
                }
            }
        }
    }

    @Test(arguments: ["en", "zh-Hans"])
    func `every phrase is translated with the same placeholders`(localization: String) throws {
        let url = try #require(Bundle.main.url(
            forResource: "AppShortcuts",
            withExtension: "strings",
            subdirectory: nil,
            localization: localization,
        ))
        let table = try #require(NSDictionary(contentsOf: url) as? [String: String])

        for shortcut in try Self.shortcuts() {
            for phrase in shortcut.phrases {
                let translated = try #require(table[phrase], "\(localization) is missing \(phrase)")
                #expect(Self.placeholders(translated) == Self.placeholders(phrase), "\(localization): \(translated)")
            }
        }
    }

    @Test
    @available(iOS 17.0, *)
    func `each Open action opens its item's page`() {
        let playlistID = UUID()
        let playlist = PlaylistEntity(id: playlistID, name: "NIGHTWALK", songCount: 3)
        #expect(OpenPlaylistIntent(target: playlist).route == .playlist(playlistID))

        let album = AlbumEntity(id: "album-summer", title: "夏日旅程", artistName: "林小雨")
        #expect(OpenAlbumIntent(target: album).route == .album(id: "album-summer", title: "夏日旅程", artistName: "林小雨"))

        let artist = ArtistEntity(id: "artist-lin", name: "林小雨", songCount: 7)
        #expect(OpenArtistIntent(target: artist).route == .artist(key: "artist-lin", name: "林小雨"))
    }
}
