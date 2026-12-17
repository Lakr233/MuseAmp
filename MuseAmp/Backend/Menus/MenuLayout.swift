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

    /// The album page's "…": the album's menu with Select, which picks
    /// songs to play, add, export or delete together.
    static let albumPage: [[MenuActionID]] = [
        [.play, .shuffle, .playNext, .addToQueue],
        [.addToPlaylist, .saveAsPlaylist, .downloadAll],
        [.goToArtist],
        [.export, .exportLyrics],
        [.select],
        [.copy],
        [.deleteFromLibrary],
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

    /// The playlist page's "…": the playlist's menu with its cover and its
    /// Reorder mode after Share, Rename and Duplicate (plan §5).
    static let playlistPage: [[MenuActionID]] = [
        [.play, .shuffle, .playNext, .addToQueue],
        [.addToPlaylist, .downloadAll],
        [.sharePlaylist, .renamePlaylist, .duplicatePlaylist],
        [.cover],
        [.reorder, .refresh],
        [.removeDuplicates],
        [.copy],
        [.clearPlaylist, .deletePlaylist],
    ]

    // MARK: Pages (plan §5)

    /// Albums, Artists and Songs: what the old "+" did, then play every
    /// row. Import, Sort By and Refresh show where they apply (Artists has
    /// no order; one artist's songs import nothing and refresh nothing).
    static let libraryPage: [[MenuActionID]] = [
        [.importSongs],
        [.play, .shuffle],
        [.sort],
        [.select, .refresh],
    ]

    static let playlistsPage: [[MenuActionID]] = [
        [.newPlaylist, .newRandomPlaylist, .importPlaylist],
        [.sort],
        [.select],
    ]

    static let downloadsPage: [[MenuActionID]] = [
        [.pauseAllDownloads],
        [.allowCellularForAll, .retryFailedDownloads],
        [.concurrentDownloads],
        [.cancelAllDownloads],
    ]

    // MARK: Selections (plan §4.8)

    static let songSelection: [[MenuActionID]] = [
        [.play, .shuffle, .playNext, .addToQueue],
        [.addToPlaylist],
        [.export],
        [.copy],
        [.deleteFromLibrary],
    ]

    static let albumSelection = songSelection

    static let artistSelection: [[MenuActionID]] = [
        [.play, .shuffle, .playNext, .addToQueue],
        [.addToPlaylist],
        [.copy],
    ]

    static let playlistSelection: [[MenuActionID]] = [
        [.play, .shuffle, .playNext, .addToQueue],
        [.addToPlaylist],
        [.deletePlaylist],
    ]

    /// Select mode with nothing selected.
    static let emptySelection: [[MenuActionID]] = [[.selectAll]]

    /// A recent search (plan §4.9).
    static let searchHistory: [[MenuActionID]] = [[.removeSearch]]

    /// The recent searches' Clear button.
    static let searchPage: [[MenuActionID]] = [[.clearSearches]]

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
        ("albumPage", albumPage),
        ("artist", artist),
        ("playlist", playlist),
        ("playlistPage", playlistPage),
        ("libraryPage", libraryPage),
        ("playlistsPage", playlistsPage),
        ("downloadsPage", downloadsPage),
        ("songSelection", songSelection),
        ("albumSelection", albumSelection),
        ("artistSelection", artistSelection),
        ("playlistSelection", playlistSelection),
        ("emptySelection", emptySelection),
        ("searchHistory", searchHistory),
        ("searchPage", searchPage),
    ]

    /// Layouts with no red action: the playing song is playing, an artist
    /// has no Delete (plan §14), and the list pages delete from Select
    /// mode. Clear asks first without being red.
    static let withoutRedActions: Set<String> = [
        "playingSong", "artist", "libraryPage", "playlistsPage", "artistSelection", "emptySelection", "searchPage",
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
        case .album:
            MenuAction.isAlbumPage(request) ? albumPage : album
        case .artist:
            artist
        case .playlist:
            MenuAction.isPlaylistPage(request) ? playlistPage : playlist
        case let .selection(selection):
            sections(for: selection)
        case let .page(page):
            sections(for: page)
        case .searchHistory:
            searchHistory
        }
    }

    private static func sections(for selection: MenuSelection) -> [[MenuActionID]] {
        guard !selection.isEmpty else {
            return emptySelection
        }
        return switch selection {
        case .songs: songSelection
        case .albums: albumSelection
        case .artists: artistSelection
        case .playlists: playlistSelection
        }
    }

    /// The album, artist and playlist pages show their subject's menu, so
    /// `MenuHost.pageButton` never plans them as pages; Now Playing has
    /// its own "…".
    private static func sections(for page: MenuPage) -> [[MenuActionID]] {
        switch page {
        case .albums, .artists, .songs: libraryPage
        case .playlists: playlistsPage
        case .downloads: downloadsPage
        case .search: searchPage
        case .album, .artist, .playlist, .nowPlaying: []
        }
    }
}
