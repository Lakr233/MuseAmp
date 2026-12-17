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

    /// An album row, a Search album, a shelf cover (plan §4.5). Export and
    /// Delete show for library albums only.
    static let album: [[MenuActionID]] = [
        [.play, .shuffle, .playNext, .addToQueue],
        [.addToPlaylist, .saveAsPlaylist, .downloadAll],
        [.goToArtist],
        [.export, .exportLyrics],
        [.copy],
        [.deleteFromLibrary],
    ]

    /// An artist row (plan §4.6): its downloaded songs, and its name. A
    /// server artist has no songs here, so only Copy Artist Name shows.
    static let artist: [[MenuActionID]] = [
        [.play, .shuffle, .playNext, .addToQueue],
        [.addToPlaylist],
        [.copyArtistName],
    ]

    /// A playlist row in the Playlists tab, the sidebar and Search (plan
    /// §4.7). Add to Playlist replaces Merge Into….
    static let playlist: [[MenuActionID]] = [
        [.play, .shuffle, .playNext, .addToQueue],
        [.addToPlaylist, .downloadAll],
        [.sharePlaylist, .renamePlaylist, .duplicatePlaylist],
        [.removeDuplicates],
        [.copy],
        [.clearPlaylist, .deletePlaylist],
    ]

    /// The one red item a subject's swipe offers, when it is not simply
    /// the first: a playlist row swipes to Delete Playlist, never to Clear,
    /// so Liked Songs has no swipe (plan §8.5).
    static func swipeAction(for subject: MenuSubject) -> MenuActionID? {
        guard case .playlist = subject else {
            return nil
        }
        return .deletePlaylist
    }

    /// Every layout by name, for the tests that check them all.
    static let all: [(name: String, sections: [[MenuActionID]])] = [
        ("song", song),
        ("playingSong", playingSong),
        ("searchLyricLine", searchLyricLine),
        ("queueItem", queueItem),
        ("download", download),
        ("album", album),
        ("artist", artist),
        ("playlist", playlist),
    ]

    /// Layouts with no red action: the playing song is playing, and an
    /// artist has no Delete (plan §14).
    static let withoutRedActions: Set<String> = ["playingSong", "artist"]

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
        case .album:
            album
        case .artist:
            artist
        case .playlist:
            playlist
        case .selection, .page, .searchHistory:
            // Phase 4 adds these layouts.
            []
        }
    }
}
