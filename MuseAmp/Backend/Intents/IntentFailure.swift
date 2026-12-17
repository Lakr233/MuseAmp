//
//  IntentFailure.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

/// Why an App Intent could not do what it was asked. Shortcuts and Siri
/// show the message in the language of the request.
nonisolated enum IntentFailure: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case playlistNotFound
    case albumNotFound
    case artistNotFound
    case emptyPlaylist
    case emptyLibrary
    /// None of the songs has a file on this device.
    case notDownloaded
    case nothingPlaying
    case likedSongsUnavailable
    case songNotAdded
    case songNotFound
    case serverNotConfigured
    case offline
    /// The server did not answer, so the album's songs are not known.
    case serverUnreachable
    /// Every song is downloaded or already in Downloads.
    case nothingToDownload

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .playlistNotFound:
            "This playlist no longer exists."
        case .albumNotFound:
            "This album is no longer in your library."
        case .artistNotFound:
            "This artist is no longer in your library."
        case .emptyPlaylist:
            "This playlist has no songs."
        case .emptyLibrary:
            "Your library has no songs."
        case .notDownloaded:
            "None of these songs is downloaded."
        case .nothingPlaying:
            "Nothing is playing."
        case .likedSongsUnavailable:
            "Liked Songs is not available right now."
        case .songNotAdded:
            "The song could not be added."
        case .songNotFound:
            "This song is no longer in your library."
        case .serverNotConfigured:
            "No server is connected."
        case .offline:
            "You're offline."
        case .serverUnreachable:
            "The server could not be reached."
        case .nothingToDownload:
            "Every song here is downloaded or downloading."
        }
    }
}
