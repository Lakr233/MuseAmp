//
//  MenuSubject.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

// Values only: what a menu is about, where it shows and how it appears.
// Nothing here touches UIKit, so the planner and its tests stay pure.

/// One song, whatever it came from: a library record or row, a server
/// song, a playlist entry, a download task or a playback track. The
/// adapters in `SongRef+Adapters.swift` keep the album and the stored
/// artwork string, so a song saved from a menu is a full entry.
nonisolated struct SongRef: Hashable, Sendable {
    var trackID: String
    /// Set for a row of a playlist (`PlaylistEntry.entryID`).
    var entryID: String?
    var title: String
    var artistName: String
    var albumID: String?
    var albumTitle: String?
    /// The string a playlist entry stores, never a file URL or a signed
    /// server URL (those carry the user name and a token).
    var artworkURL: String?
    var durationMillis: Int?
    var trackNumber: Int?
    /// Lyrics a playlist row carries (an imported list), kept when the row
    /// is copied to another playlist.
    var lyrics: String?
    /// The server's cover art ID of a server song. A download request signs
    /// a cover URL from it for this session; a playlist entry never stores
    /// it.
    var coverArtID: String?
    /// The file a library row already knows, relative to the audio folder,
    /// so playing it needs no lookup. Never stored either.
    var relativePath: String?

    init(
        trackID: String,
        entryID: String? = nil,
        title: String,
        artistName: String,
        albumID: String? = nil,
        albumTitle: String? = nil,
        artworkURL: String? = nil,
        durationMillis: Int? = nil,
        trackNumber: Int? = nil,
        lyrics: String? = nil,
        coverArtID: String? = nil,
        relativePath: String? = nil,
    ) {
        self.trackID = trackID
        self.entryID = entryID
        self.title = title
        self.artistName = artistName
        self.albumID = albumID?.nilIfEmpty
        self.albumTitle = albumTitle?.nilIfEmpty
        self.artworkURL = artworkURL?.nilIfEmpty
        self.durationMillis = durationMillis
        self.trackNumber = trackNumber
        self.lyrics = lyrics?.nilIfEmpty
        self.coverArtID = coverArtID?.nilIfEmpty
        self.relativePath = relativePath?.nilIfEmpty
    }
}

nonisolated struct AlbumRef: Hashable, Sendable {
    nonisolated enum Origin: Hashable, Sendable {
        case library
        case catalog
    }

    /// Library album ID or server album ID.
    var id: String
    var title: String
    var artistName: String
    var origin: Origin
}

/// A lyric line of a song: Search lyric results and Now Playing lyrics.
nonisolated struct LyricLineRef: Hashable, Sendable {
    var song: SongRef
    /// Where the line starts, when the lyrics are timed.
    var time: TimeInterval?
    var text: String
}

nonisolated enum MenuSubject: Hashable, Sendable {
    case song(SongRef)
    /// A row of the playback queue; `index` is its queue index.
    case queueItem(index: Int, song: SongRef)
    case download(trackID: String)
    case lyricLine(LyricLineRef)
    case album(AlbumRef)
    case artist(ArtistReference)
    case playlist(UUID)
    case selection(MenuSelection)
    /// The page's top-right "…".
    case page(MenuPage)
    case searchHistory(query: String)
}

nonisolated enum MenuSelection: Hashable, Sendable {
    case songs([SongRef])
    case albums([AlbumRef])
    case artists([ArtistReference])
    case playlists([UUID])
}

nonisolated enum MenuPage: Hashable, Sendable {
    case albums
    case artists
    case songs(artistKey: String?)
    case playlists
    case album(AlbumRef)
    case artist(ArtistReference)
    case playlist(UUID)
    case downloads
    case nowPlaying
    /// Search has no "…"; its Clear button asks through the catalogue.
    case search

    /// Names the page's "…" for UI tests and VoiceOver tooling.
    var identifierPrefix: String {
        switch self {
        case .albums: "albums"
        case .artists: "artists"
        case .songs: "songs"
        case .playlists: "playlists"
        case .album: "album"
        case .artist: "artist"
        case .playlist: "playlist"
        case .downloads: "downloads"
        case .nowPlaying: "nowPlaying"
        case .search: "search"
        }
    }

    /// The album, artist and playlist pages show their subject's own menu
    /// (plan §5); the other pages have one of their own.
    var listSubject: MenuSubject? {
        switch self {
        case let .album(album): .album(album)
        case let .artist(artist): .artist(artist)
        case let .playlist(id): .playlist(id)
        default: nil
        }
    }

    /// A list page whose "…" plays every row: Albums, Artists, Songs.
    var playsItsRows: Bool {
        switch self {
        case .albums, .artists, .songs: true
        default: false
        }
    }
}

nonisolated extension MenuSelection {
    var count: Int {
        switch self {
        case let .songs(songs): songs.count
        case let .albums(albums): albums.count
        case let .artists(artists): artists.count
        case let .playlists(ids): ids.count
        }
    }

    var isEmpty: Bool {
        count == 0
    }

    /// The same kind of selection with nothing in it.
    var emptied: MenuSelection {
        switch self {
        case .songs: .songs([])
        case .albums: .albums([])
        case .artists: .artists([])
        case .playlists: .playlists([])
        }
    }
}

/// Where the subject is shown. It decides exclusions (this playlist, this
/// page's artist, this album), never which actions exist.
nonisolated struct MenuPlace: Hashable, Sendable {
    nonisolated enum Screen: Hashable, Sendable {
        case albums
        case artists
        case songs(artistKey: String?)
        case playlists
        case album(id: String)
        case artist(key: String)
        case playlist(id: UUID)
        case search
        case downloads
        case sidebar
        case miniPlayer
        case nowPlaying
        case queue
        case lyrics
    }

    var screen: Screen
    var isSelecting: Bool

    init(_ screen: Screen, isSelecting: Bool = false) {
        self.screen = screen
        self.isSelecting = isSelecting
    }

    /// The playlist on screen, which Add to Playlist leaves out.
    var playlistID: UUID? {
        guard case let .playlist(id) = screen else {
            return nil
        }
        return id
    }

    /// The artist whose page or song list this is, which Go to Artist
    /// leaves out.
    var artistKey: String? {
        switch screen {
        case let .artist(key): key
        case let .songs(artistKey): artistKey
        default: nil
        }
    }

    /// The album whose page this is, which Go to Album leaves out.
    var albumID: String? {
        guard case let .album(id) = screen else {
            return nil
        }
        return id
    }

    /// The mini player and Now Playing show the playing song.
    var showsPlayingSong: Bool {
        screen == .miniPlayer || screen == .nowPlaying
    }

    /// The lists with a Select mode (plan §4.8): the four library tabs and
    /// the album page. A two-finger pan over their rows enters it.
    var hasSelectMode: Bool {
        switch screen {
        case .albums, .artists, .songs, .playlists, .album: true
        default: false
        }
    }
}

nonisolated enum MenuSurface: Hashable, Sendable {
    case contextMenu
    case pageButton
    case swipe
    case drag
    case menuBar
    case accessibility
}

nonisolated struct MenuRequest {
    var subject: MenuSubject
    var place: MenuPlace
    var surface: MenuSurface
    /// What Play plays around one song (the list on screen), read at tap
    /// time.
    var playContext: (@MainActor () -> [SongRef])?
    /// The songs of a list subject when the screen holds them already (an
    /// album page shows its album's songs), so they are not read again.
    var knownSongs: (@MainActor () -> [SongRef]?)?
    /// Facts no item of this menu reads, so the quick read skips them: the
    /// menu bar's Song menu never asks which songs are downloaded, a
    /// library query and a file check each time the menu is checked.
    var leavesOut: Set<FactKind> = []

    init(
        subject: MenuSubject,
        place: MenuPlace,
        surface: MenuSurface = .contextMenu,
        playContext: (@MainActor () -> [SongRef])? = nil,
        knownSongs: (@MainActor () -> [SongRef]?)? = nil,
        leavesOut: Set<FactKind> = [],
    ) {
        self.subject = subject
        self.place = place
        self.surface = surface
        self.playContext = playContext
        self.knownSongs = knownSongs
        self.leavesOut = leavesOut
    }
}

/// A context menu's identifier: the subject, never an `IndexPath`, so the
/// preview and the commit find the row the menu was opened on even after
/// the list moved.
nonisolated struct MenuItemID: Hashable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// `rowKey` names the row when the subject alone does not: the same
    /// song twice on an album page, or a queue row, whose index changes
    /// when the queue does. Screens pass their data source's item ID.
    init(_ subject: MenuSubject, rowKey: String?) {
        if let rowKey {
            self.init(rawValue: "row:\(rowKey)")
        } else {
            self.init(subject)
        }
    }

    init(_ subject: MenuSubject) {
        rawValue = switch subject {
        case let .song(song):
            ["song", song.trackID, song.entryID ?? ""].joined(separator: ":")
        case let .queueItem(index, song):
            "queue:\(index):\(song.trackID)"
        case let .download(trackID):
            "download:\(trackID)"
        case let .lyricLine(line):
            "lyric:\(line.song.trackID):\(line.time.map { String($0) } ?? ""):\(line.text)"
        case let .album(album):
            "album:\(album.id)"
        case let .artist(artist):
            "artist:\(artist.key)"
        case let .playlist(id):
            "playlist:\(id.uuidString)"
        case .selection:
            "selection"
        case let .page(page):
            "page:\(page.identifierPrefix)"
        case let .searchHistory(query):
            "search:\(query)"
        }
    }

    /// What `UIContextMenuConfiguration` stores.
    var identifier: NSString {
        rawValue as NSString
    }

    init?(identifier: Any?) {
        guard let string = identifier as? String ?? (identifier as? NSString).map({ $0 as String }) else {
            return nil
        }
        rawValue = string
    }

    /// The row key this identifier was made from, if any.
    var rowKey: String? {
        rawValue.hasPrefix("row:") ? String(rawValue.dropFirst(4)) : nil
    }
}

nonisolated extension MenuSubject {
    /// The songs the subject stands for when no fact is needed to know
    /// them. A download task's song is in the facts.
    var songs: [SongRef] {
        switch self {
        case let .song(song): [song]
        case let .queueItem(_, song): [song]
        case let .lyricLine(line): [line.song]
        case let .selection(.songs(songs)): songs
        default: []
        }
    }

    /// One song: a song row, a queue row, a lyric line or a download task.
    /// Song actions (Like, Go to Album, Repair, …) are offered only for
    /// these, never for an album that happens to hold one song.
    var isSingleSong: Bool {
        switch self {
        case .song, .queueItem, .lyricLine, .download: true
        default: false
        }
    }

    /// An album, an artist or a playlist: a list whose songs are a fact.
    var isList: Bool {
        switch self {
        case .album, .artist, .playlist: true
        default: false
        }
    }

    /// A selection of Select mode.
    var selection: MenuSelection? {
        guard case let .selection(selection) = self else {
            return nil
        }
        return selection
    }

    /// Songs that are a fact (`MenuFacts.listSongs`) rather than part of
    /// the subject: a list, a selection of lists, a page that plays its
    /// rows.
    var readsSongsAsFact: Bool {
        switch self {
        case .album, .artist, .playlist:
            true
        case .selection(.albums), .selection(.artists), .selection(.playlists):
            true
        case let .page(page):
            page.playsItsRows
        default:
            false
        }
    }

    /// Plays as a list does: the downloaded songs in order, asking to
    /// download them all when none is (decision 1). One song plays within
    /// the list on screen instead.
    var playsAsList: Bool {
        isList || selection != nil || readsSongsAsFact
    }

    /// An artist may have no downloaded song, and has no Download All, so
    /// its play items wait for its songs; Add to Playlist reads them when
    /// picked. An album row always has songs (read when an item is
    /// picked) and a playlist's are in memory.
    var songsDecideListItems: Bool {
        guard case .artist = self else {
            return false
        }
        return true
    }

    /// A list that may have no song here and can fetch them all: an
    /// album, a playlist, selected playlists. Play then asks to download
    /// them all (decision 1).
    var downloadsAllBeforePlaying: Bool {
        switch self {
        case .album, .playlist, .selection(.playlists): true
        default: false
        }
    }

    /// The album the menu is about.
    var albumRef: AlbumRef? {
        guard case let .album(album) = self else {
            return nil
        }
        return album
    }

    /// The playlist the menu is about.
    var playlistID: UUID? {
        guard case let .playlist(id) = self else {
            return nil
        }
        return id
    }
}
