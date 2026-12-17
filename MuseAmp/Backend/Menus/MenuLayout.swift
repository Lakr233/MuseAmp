//
//  MenuLayout.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

/// The order of each subject's menu, written once. Each inner array is an
/// inline section; the planner drops hidden items and empty sections.
enum MenuLayout {
    /// Every song row everywhere (plan §4.1).
    static let song: [[MenuActionID]] = [
        [.play, .playNext, .addToQueue, .like],
        [.addToPlaylist, .download, .goToAlbum, .goToArtist],
        [.export, .exportLyrics, .reloadLyrics],
        [.copy],
        [.repairArtwork],
        [.removeFromPlaylist, .deleteFromLibrary],
    ]

    /// The playing song in the mini player and Now Playing: no play items
    /// (the song is playing) and no delete.
    static let playingSong: [[MenuActionID]] = [
        [.like],
        [.addToPlaylist, .goToAlbum, .goToArtist],
        [.showLyrics, .showQueue],
        [.export, .exportLyrics, .reloadLyrics],
        [.copy],
        [.repairArtwork],
    ]

    /// A Search lyric result keeps its two leading items, then the song's
    /// menu.
    static let searchLyricLine: [[MenuActionID]] = [[.playFromHere, .copyLine]] + song

    /// A row of the Now Playing queue (plan §4.2).
    static let queueItem: [[MenuActionID]] = [
        [.playFromBeginning, .playFromHere, .playNext],
        [.like, .addToPlaylist, .goToAlbum, .goToArtist],
        [.copy],
        [.removeFromQueue],
    ]

    /// A Downloads row (plan §4.3).
    static let download: [[MenuActionID]] = [
        [.retryDownload, .allowCellular],
        [.like, .addToPlaylist, .goToAlbum, .goToArtist],
        [.reloadLyrics],
        [.copy],
        [.cancelDownload],
    ]

    /// Every layout by name, for the tests that check them all.
    static let all: [(name: String, sections: [[MenuActionID]])] = [
        ("song", song),
        ("playingSong", playingSong),
        ("searchLyricLine", searchLyricLine),
        ("queueItem", queueItem),
        ("download", download),
    ]

    static func sections(for request: MenuRequest) -> [[MenuActionID]] {
        switch request.subject {
        case .song:
            request.place.showsPlayingSong ? playingSong : song
        case .queueItem:
            queueItem
        case .download:
            download
        case .lyricLine:
            // Now Playing lyric lines keep `LyricLineMenuProvider`.
            request.place.screen == .search ? searchLyricLine : []
        case .album, .artist, .playlist, .selection, .page, .searchHistory:
            // Phases 3 and 4 add these layouts.
            []
        }
    }
}
