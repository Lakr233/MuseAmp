//
//  MenuCatalogue.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

/// Every menu action, by a stable name. The raw value names commands on
/// the Mac menu bar and in logs.
nonisolated enum MenuActionID: String, CaseIterable, Hashable, Sendable {
    // Play
    case play
    case shuffle
    case playNext
    case addToQueue
    case like
    case playFromHere
    case playFromBeginning
    case retryDownload
    case allowCellular
    // Library
    case addToPlaylist
    case newPlaylist
    case saveAsPlaylist
    case download
    case downloadAll
    // Go to
    case goToAlbum
    case goToArtist
    case showLyrics
    case showQueue
    // Share
    case export
    case exportLyrics
    case reloadLyrics
    case sharePlaylist
    case renamePlaylist
    case duplicatePlaylist
    // Copy
    case copy
    case copySongNames
    case copyArtistName
    case copyLine
    // Fix
    case removeDuplicates
    case repairArtwork
    // Remove
    case removeFromPlaylist
    case removeFromQueue
    case cancelDownload
    case deleteFromLibrary
    case clearPlaylist
    case deletePlaylist
}

/// The section order every subject follows: play, library, go to, share,
/// copy, fix, then remove (red, last).
nonisolated enum MenuGroup: Int, Comparable, Hashable, Sendable {
    case play
    case library
    case goTo
    case share
    case copy
    case fix
    case remove

    static func < (lhs: MenuGroup, rhs: MenuGroup) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

nonisolated enum MenuAvailability: Hashable, Sendable {
    case shown
    case disabled(subtitle: String?)
    case hidden
}

/// The alert a red action asks first. Cancel never performs; the confirm
/// button is always destructive and reuses the action's title.
nonisolated struct MenuConfirmation: Hashable, Sendable {
    var title: String
    var message: String
    var confirmTitle: String
}

/// What a pick in a submenu carries to `perform`.
nonisolated enum MenuArgument: Hashable, Sendable {
    case none
    case playlist(UUID)
    case artist(ArtistReference)
    case text(String)
}

/// One entry of a submenu: a playlist, an artist, a value to copy.
nonisolated struct MenuChoice: Hashable, Sendable {
    /// The action the pick performs; the submenu's own action when nil.
    var action: MenuActionID?
    var title: String
    var subtitle: String?
    var symbol: String
    var argument: MenuArgument
    var isDisabled: Bool

    init(
        action: MenuActionID? = nil,
        title: String,
        subtitle: String? = nil,
        symbol: String,
        argument: MenuArgument = .none,
        isDisabled: Bool = false,
    ) {
        self.action = action
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.argument = argument
        self.isDisabled = isDisabled
    }
}

/// One action, declared once: its name, symbol, colour, when it shows,
/// whether it asks first and what it does. Every surface (long-press,
/// "…", swipe, VoiceOver) takes all of it from here.
struct MenuAction {
    // Main actor like the rest of the app target, so a rule may read
    // `ArtistMenuProvider.symbol` or call the shared rules below.
    typealias Text = @MainActor (MenuFacts, MenuSubject) -> String
    typealias Rule = @MainActor (MenuFacts, MenuRequest) -> MenuAvailability
    typealias Choices = @MainActor (MenuFacts, MenuRequest) -> [[MenuChoice]]
    typealias Subtitle = @MainActor (MenuFacts, MenuSubject) -> String?
    typealias Confirm = @MainActor (MenuFacts, MenuSubject) -> MenuConfirmation

    let id: MenuActionID
    let group: MenuGroup
    let title: Text
    /// The swipe label ("Delete", "Remove", "Cancel"); VoiceOver reads the
    /// full title.
    let shortTitle: String?
    let symbol: Text
    let isDestructive: Bool
    /// Facts the rules read. A kind not loaded when the menu opens makes
    /// the item pending.
    let needs: Set<FactKind>
    /// Acts on the songs of an album, an artist or a playlist. `perform`
    /// reads them first when the menu did not; an artist's songs also
    /// decide whether the item shows (`MenuSubject.songsDecideListItems`).
    let readsListSongs: Bool
    let availability: Rule
    let subtitle: Subtitle?
    /// Makes the item a submenu of these sections.
    let choices: Choices?
    /// A submenu with a single choice shows as that one action (Go to
    /// Artist for a song with one artist).
    let collapsesSingleChoice: Bool
    let confirmation: Confirm?
    let perform: @MainActor (MenuInvocation) async -> Void

    init(
        id: MenuActionID,
        group: MenuGroup,
        title: @escaping Text,
        shortTitle: String? = nil,
        symbol: @escaping Text,
        isDestructive: Bool = false,
        needs: Set<FactKind> = [],
        readsListSongs: Bool = false,
        availability: @escaping Rule,
        subtitle: Subtitle? = nil,
        choices: Choices? = nil,
        collapsesSingleChoice: Bool = false,
        confirmation: Confirm? = nil,
        perform: @escaping @MainActor (MenuInvocation) async -> Void,
    ) {
        self.id = id
        self.group = group
        self.title = title
        self.shortTitle = shortTitle
        self.symbol = symbol
        self.isDestructive = isDestructive
        self.needs = needs
        self.readsListSongs = readsListSongs
        self.availability = availability
        self.subtitle = subtitle
        self.choices = choices
        self.collapsesSingleChoice = collapsesSingleChoice
        self.confirmation = confirmation
        self.perform = perform
    }

    /// The same title for every subject.
    static func fixed(_ text: String) -> Text {
        { _, _ in text }
    }

    /// What must be loaded before the item can be planned for `subject`.
    /// An item on a list's songs reads them when picked, so it does not
    /// wait for them, unless they decide whether it shows: an artist's
    /// play items. Add to Playlist never waits, so its submenu is there
    /// at once, for VoiceOver too (review-p3 H1).
    func needs(for subject: MenuSubject) -> Set<FactKind> {
        guard readsListSongs, subject.isList else {
            return needs
        }
        let songKinds: Set<FactKind> = [.songs, .downloaded]
        let songsDecide = subject.songsDecideListItems && group == .play
        return songsDecide ? needs.union(songKinds) : needs.subtracting(songKinds)
    }
}

/// What `perform` receives: the subject captured when the menu opened, the
/// pick, the facts the menu showed and who carries the action out.
struct MenuInvocation {
    let action: MenuActionID
    let subject: MenuSubject
    let place: MenuPlace
    let argument: MenuArgument
    let facts: MenuFacts
    /// Reads the list on screen. Only the actions that play within it call
    /// it, so Like or Export on a long list maps nothing (review M4).
    let readPlayContext: @MainActor () -> [SongRef]
    let performer: any MenuPerforming

    init(
        action: MenuActionID,
        subject: MenuSubject,
        place: MenuPlace,
        argument: MenuArgument,
        facts: MenuFacts,
        playContext: @escaping @MainActor () -> [SongRef] = { [] },
        performer: any MenuPerforming,
    ) {
        self.action = action
        self.subject = subject
        self.place = place
        self.argument = argument
        self.facts = facts
        readPlayContext = playContext
        self.performer = performer
    }

    var songs: [SongRef] {
        facts.songs(of: subject)
    }

    /// The list on screen, read at tap time.
    @MainActor var playContext: [SongRef] {
        readPlayContext()
    }
}

/// The verbs actions are written in. `MenuHost` carries them out with the
/// app's stores and presenters; tests record them.
@MainActor
protocol MenuPerforming: AnyObject {
    /// Plays one song in its list, or a list. A song without a file asks
    /// to download first (decision 1).
    func play(_ songs: [SongRef], context: [SongRef]) async
    func play(_ line: LyricLineRef, context: [SongRef]) async
    func playNext(_ songs: [SongRef]) async
    func addToQueue(_ songs: [SongRef]) async
    func playQueue(from index: Int)
    func playQueueItemNext(at index: Int) async
    func restartCurrentSong()
    func removeFromQueue(at index: Int)
    func toggleLike(_ song: SongRef)
    func addToPlaylist(_ songs: [SongRef], playlistID: UUID)
    /// Asks for a name, pre-filled with `name`.
    func addToNewPlaylist(_ songs: [SongRef], name: String)
    func download(_ song: SongRef) async
    func retryDownload(trackID: String)
    func allowCellularDownload(trackID: String)
    func cancelDownload(trackID: String)
    func goToAlbum(_ song: SongRef)
    func goToArtist(_ artist: ArtistReference)
    func showLyrics()
    func showQueue()
    func exportSongs(_ songs: [SongRef])
    func exportLyrics(_ songs: [SongRef])
    func reloadLyrics(_ song: SongRef)
    func copy(_ text: String)
    func repairArtwork(_ song: SongRef)
    func removeFromPlaylist(_ song: SongRef, playlistID: UUID)
    func deleteFromLibrary(_ songs: [SongRef])

    // Lists: an album, an artist or a playlist.

    /// Plays or queues the downloaded songs, in order; with none
    /// downloaded, asks to download them all (decision 1).
    func playList(_ songs: [SongRef], mode: MenuListPlayMode, subject: MenuSubject) async
    /// One write, the album's name, no prompt.
    func saveAsPlaylist(_ songs: [SongRef], name: String)
    /// Downloads the songs not on this device. An album asks the server
    /// for its tracks, which carry their covers.
    func downloadAll(_ songs: [SongRef], album: AlbumRef?) async
    func sharePlaylist(_ id: UUID)
    func renamePlaylist(_ id: UUID)
    func duplicatePlaylist(_ id: UUID)
    func removeDuplicates(in id: UUID)
    func clearPlaylist(_ id: UUID)
    func deletePlaylist(_ id: UUID)
}

/// How a list's songs start.
nonisolated enum MenuListPlayMode: Hashable, Sendable {
    case play
    case shuffle
    case next
    case queue
}

/// Every action, declared once in the group files beside this one.
enum MenuCatalogue {
    static let all: [MenuAction] = playActions
        + libraryActions
        + goToActions
        + shareActions
        + playlistActions
        + copyActions
        + fixActions
        + removeActions

    private static let byID: [MenuActionID: MenuAction] = Dictionary(
        all.map { ($0.id, $0) },
        uniquingKeysWith: { first, _ in first },
    )

    static func action(_ id: MenuActionID) -> MenuAction {
        guard let action = byID[id] else {
            preconditionFailure("MenuCatalogue has no action \(id.rawValue)")
        }
        return action
    }

    /// Red actions that do not ask first (decision 3): taking a song off
    /// the queue and cancelling one download.
    static let unconfirmedDestructiveActions: Set<MenuActionID> = [.removeFromQueue, .cancelDownload]

    /// The one action that asks first without being red: Remove Duplicates
    /// keeps a copy of every song (plan §4.7).
    static let confirmedPlainActions: Set<MenuActionID> = [.removeDuplicates]

    /// Actions that take away the row the menu was opened on: they run
    /// once the menu has closed (`MenuHost.afterContextMenuCloses`).
    static let waitsForMenuToClose: Set<MenuActionID> = [.removeFromQueue, .cancelDownload]
}

// MARK: - Rules shared by the group files

extension ArtistReference {
    /// The name a menu shows and copies.
    var menuName: String {
        name.nilIfEmpty ?? String(localized: "Unknown Artist")
    }
}

nonisolated extension MenuSubject {
    /// The queue index of a queue row.
    var queueIndex: Int? {
        guard case let .queueItem(index, _) = self else {
            return nil
        }
        return index
    }
}

extension MenuAction {
    /// Shown for one song (a song row, a queue row, a lyric line, a
    /// download task), never for an album of one song.
    static func oneSong(_ facts: MenuFacts, _ request: MenuRequest) -> MenuAvailability {
        request.subject.isSingleSong && facts.songs(of: request.subject).count == 1 ? .shown : .hidden
    }

    /// Shown for songs, song selections and lists that have something to
    /// play, not for queue rows or tasks. An album row always has songs
    /// (they are read when picked); an artist needs a downloaded one,
    /// having no Download All; a playlist needs one.
    static func songList(_ facts: MenuFacts, _ request: MenuRequest) -> MenuAvailability {
        switch request.subject {
        case .song, .lyricLine, .selection(.songs), .playlist:
            facts.songs(of: request.subject).isEmpty ? .hidden : .shown
        case .album:
            .shown
        case .artist:
            facts.listSongs.contains(where: facts.isDownloaded) ? .shown : .hidden
        default:
            .hidden
        }
    }

    /// Shown for an album, an artist or a playlist.
    static func list(_: MenuFacts, _ request: MenuRequest) -> MenuAvailability {
        request.subject.isList ? .shown : .hidden
    }

    /// Shown for a playlist; `allowsLiked` false leaves Liked Songs out.
    static func playlist(allowsLiked: Bool) -> Rule {
        { _, request in
            guard let id = request.subject.playlistID else {
                return .hidden
            }
            return allowsLiked || id != Playlist.likedSongsPlaylistID ? .shown : .hidden
        }
    }

    /// The name New Playlist… starts with: the album's title, the
    /// artist's name, "*Name* Copy" for a playlist (decision 2).
    static func newPlaylistName(_ facts: MenuFacts, _ subject: MenuSubject) -> String {
        switch subject {
        case let .album(album):
            album.title
        case let .artist(artist):
            artist.name
        case let .playlist(id):
            facts.playlist(id).map { String(localized: "\($0.name) Copy") } ?? ""
        default:
            ""
        }
    }
}
