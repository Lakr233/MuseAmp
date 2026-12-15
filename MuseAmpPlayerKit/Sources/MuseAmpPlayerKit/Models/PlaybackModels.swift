//
//  PlaybackModels.swift
//  MuseAmpPlayerKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

public enum RepeatMode: String, Sendable, Hashable, CaseIterable, Codable {
    case off
    case track
    case queue
}

public enum TransitionReason: Sendable {
    case natural
    case userNext
    case userPrevious
    case userSkip(toIndex: Int)
    case itemFailed
}

public enum PlaybackState: Sendable, Hashable {
    case idle
    case playing
    case paused
    case buffering
    case error(String)

    public var isActive: Bool {
        switch self {
        case .playing, .paused, .buffering: true
        case .idle, .error: false
        }
    }
}

public struct QueueSnapshot: Sendable {
    public let history: [PlayerItem]
    public let nowPlaying: PlayerItem?
    public let upcoming: [PlayerItem]
    public let shuffled: Bool
    public let repeatMode: RepeatMode

    public var orderedItems: [PlayerItem] {
        guard let nowPlaying else {
            return history + upcoming
        }
        return history + [nowPlaying] + upcoming
    }

    public var currentIndex: Int? {
        nowPlaying == nil ? nil : history.count
    }

    public var totalCount: Int {
        history.count + (nowPlaying == nil ? 0 : 1) + upcoming.count
    }
}

public struct PlayerItem: Sendable, Hashable, Identifiable {
    public let id: String
    public let url: URL
    public let title: String
    public let artist: String
    public let album: String
    public let artworkURL: URL?
    public let durationInSeconds: TimeInterval?

    public init(
        id: String,
        url: URL,
        title: String,
        artist: String,
        album: String,
        artworkURL: URL? = nil,
        durationInSeconds: TimeInterval? = nil,
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.durationInSeconds = durationInSeconds
    }
}
