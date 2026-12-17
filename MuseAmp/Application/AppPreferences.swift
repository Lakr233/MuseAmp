//
//  AppPreferences.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

#if canImport(ConfigurableKit)
    import ConfigurableKit
#endif
import Foundation

nonisolated struct SubsonicConfiguration: Equatable, Sendable {
    let baseURL: URL
    let username: String
    let password: String
}

enum AppPreferences {
    nonisolated static let subsonicServerURLKey = "wiki.qaq.museamp.settings.subsonic-server-url"
    nonisolated static let subsonicUsernameKey = "wiki.qaq.museamp.settings.subsonic-username"
    nonisolated static let subsonicPasswordKey = "wiki.qaq.museamp.settings.subsonic-password"
    nonisolated static let lyricsAutoConvertChineseKey = "wiki.qaq.museamp.settings.lyrics-auto-convert-chinese"
    nonisolated static let cleanSongTitleKey = "wiki.qaq.museamp.settings.clean-song-title"
    nonisolated static let playHistoryEnabledKey = "wiki.qaq.museamp.settings.play-history-enabled"
    nonisolated static let searchHistoryEnabledKey = "wiki.qaq.museamp.settings.search-history-enabled"
    nonisolated static let includeSongsInBackupKey = "wiki.qaq.museamp.settings.include-songs-in-backup"
    nonisolated static let maxConcurrentDownloadsKey = "wiki.qaq.museamp.settings.max-concurrent-downloads"
    nonisolated static let libraryAlbumSortOptionKey = "wiki.qaq.museamp.sort.library-albums"
    nonisolated static let songsSortOptionKey = "wiki.qaq.museamp.sort.songs"
    nonisolated static let playlistsSortOptionKey = "wiki.qaq.museamp.sort.playlists"
    nonisolated static let defaultAPIBaseURL = URL(string: "https://example.com/rest")!

    nonisolated static var currentSubsonicConfiguration: SubsonicConfiguration? {
        guard let baseURL = normalizeSubsonicServerURL(preferenceValue(forKey: subsonicServerURLKey, defaultValue: "")) else {
            return nil
        }

        let username = preferenceValue(forKey: subsonicUsernameKey, defaultValue: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let password = preferenceValue(forKey: subsonicPasswordKey, defaultValue: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard username.isEmpty == false, password.isEmpty == false else {
            return nil
        }

        return SubsonicConfiguration(
            baseURL: baseURL,
            username: username,
            password: password,
        )
    }

    nonisolated static var isLyricsAutoConvertChineseEnabled: Bool {
        preferenceValue(forKey: lyricsAutoConvertChineseKey, defaultValue: false)
    }

    nonisolated static var isCleanSongTitleEnabled: Bool {
        preferenceValue(forKey: cleanSongTitleKey, defaultValue: false)
    }

    /// The Play History and Search History switches in Settings > Advanced
    /// start on. Stores read them by key, so a test can use a key of its own.
    nonisolated static func isHistoryEnabled(forKey key: String) -> Bool {
        preferenceValue(forKey: key, defaultValue: true)
    }

    /// The Include Songs in Backups switch in Settings starts off, which
    /// keeps the whole library out of backups. `LibraryBackupStore` reads it
    /// by key, so a test can use a key of its own.
    nonisolated static func isSongsInBackupEnabled(forKey key: String = includeSongsInBackupKey) -> Bool {
        preferenceValue(forKey: key, defaultValue: false)
    }

    nonisolated static var maxConcurrentDownloads: Int {
        max(1, min(preferenceValue(forKey: maxConcurrentDownloadsKey, defaultValue: 1), 8))
    }

    nonisolated static func normalizeSubsonicServerURL(_ input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else {
            return nil
        }

        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard var components = URLComponents(string: candidate) else {
            return nil
        }
        guard components.host?.isEmpty == false else {
            return nil
        }

        components.query = nil
        components.fragment = nil

        let normalizedPath: String = if components.path.isEmpty || components.path == "/" {
            "/rest"
        } else {
            components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        }
        components.path = normalizedPath.hasSuffix("/rest") ? normalizedPath : normalizedPath + "/rest"

        return components.url
    }

    nonisolated static func displayServerURL(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.query = nil
        components.fragment = nil
        return components.url?.absoluteString ?? url.absoluteString
    }

    nonisolated static func setSubsonicConfiguration(_ configuration: SubsonicConfiguration) {
        writeSubsonicConfiguration(
            serverURL: displayServerURL(for: configuration.baseURL),
            username: configuration.username,
            password: configuration.password,
        )
    }

    nonisolated static func clearSubsonicConfiguration() {
        writeSubsonicConfiguration(serverURL: "", username: "", password: "")
    }

    private nonisolated static func writeSubsonicConfiguration(
        serverURL: String,
        username: String,
        password: String,
    ) {
        setPreferenceValue(serverURL, forKey: subsonicServerURLKey)
        setPreferenceValue(username, forKey: subsonicUsernameKey)
        setPreferenceValue(password, forKey: subsonicPasswordKey)
        NotificationCenter.default.post(name: .serverConfigurationDidChange, object: nil)
    }

    private nonisolated static func preferenceValue<T: Codable>(forKey key: String, defaultValue: T) -> T {
        #if canImport(ConfigurableKit)
            ConfigurableKit.value(forKey: key, defaultValue: defaultValue)
        #else
            defaultValue
        #endif
    }

    private nonisolated static func setPreferenceValue(_ value: some Codable, forKey key: String) {
        #if canImport(ConfigurableKit)
            ConfigurableKit.set(value: value, forKey: key)
        #endif
    }

    nonisolated static func storedSortOption<T: RawRepresentable>(
        forKey key: String,
        defaultValue: T,
    ) -> T where T.RawValue == String {
        guard let storedValue = UserDefaults.standard.string(forKey: key),
              let option = T(rawValue: storedValue)
        else {
            return defaultValue
        }
        return option
    }

    nonisolated static func setStoredSortOption<T: RawRepresentable>(
        _ option: T,
        forKey key: String,
    ) where T.RawValue == String {
        UserDefaults.standard.set(option.rawValue, forKey: key)
    }
}
