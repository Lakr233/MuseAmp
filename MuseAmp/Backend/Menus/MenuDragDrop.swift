//
//  MenuDragDrop.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpDatabaseKit

// Drag and drop as values (plan §7): what a drop lands on, what it carries
// and what it does. Lists say only what they are; `MenuHost+Drag` reads a
// session into these values and carries the drop out, so every list drops
// the same way.

/// Where a drop lands.
nonisolated enum MenuDropTarget: Hashable, Sendable {
    /// A playlist row (the Playlists tab, the sidebar): songs are added to
    /// the playlist.
    case playlist(UUID)
    /// The playlist page, at the gap before its song `index` (its count
    /// for the end): its own rows move there, songs from outside go in
    /// there.
    case playlistPage(UUID, index: Int)
    /// The album and song lists and the app window: files are imported.
    case library
    /// Album and artist rows and pages. Albums and artists come from the
    /// songs' tags, so nothing can be put on them; files dropped there are
    /// still imported.
    case refusing

    /// The playlist the drop adds to, if any.
    var playlistID: UUID? {
        switch self {
        case let .playlist(id), let .playlistPage(id, _): id
        case .library, .refusing: nil
        }
    }
}

/// One item of a drop, as the host reads it.
nonisolated enum MenuDropItem: Hashable, Sendable {
    /// Dragged within the app: the drag item's local object.
    case subject(MenuSubject)
    case audioFile
    case folder
    /// A `.musiclist` file.
    case playlistFile
    /// Text, an image, a page: nothing a drop here takes.
    case unsupported

    var isSubject: Bool {
        if case .subject = self {
            return true
        }
        return false
    }

    var isFile: Bool {
        switch self {
        case .audioFile, .folder, .playlistFile: true
        case .subject, .unsupported: false
        }
    }
}

/// What a drop does when released: the proposal the list shows.
nonisolated enum MenuDropOperation: Hashable, Sendable {
    /// Adds songs, inserts them or imports files.
    case copy
    /// Rows of the playlist page moved within it.
    case move
    /// Shown as not allowed: something the target can never take.
    case forbidden
    /// Nothing to do here; no sign.
    case cancel
}

nonisolated enum MenuDragDrop {
    // MARK: Proposals

    /// The operation a drop of `items` onto `target` proposes.
    /// `isOwnDrag` is a drag that started in the list it is over: on the
    /// playlist page its rows move; over a playlist row it goes in as any
    /// drag does; anywhere else it shows no sign.
    static func operation(
        for items: [MenuDropItem],
        onto target: MenuDropTarget,
        isOwnDrag: Bool = false,
    ) -> MenuDropOperation {
        guard !items.isEmpty else {
            return .cancel
        }
        switch target {
        case let .playlist(id), let .playlistPage(id, _):
            if isOwnDrag, case .playlistPage = target {
                return .move
            }
            if items.contains(where: { accepts($0, intoPlaylist: id) }) {
                return .copy
            }
            // A playlist over its own row, text and the like: nothing to do,
            // and no sign while the finger passes.
            return .cancel
        case .library, .refusing:
            if isOwnDrag {
                return .cancel
            }
            if items.contains(where: \.isFile) {
                return .copy
            }
            guard case .refusing = target else {
                return .cancel
            }
            return items.contains(where: \.isSubject) ? .forbidden : .cancel
        }
    }

    /// Whether a playlist takes the item: anything with songs, and audio
    /// and playlist files. A playlist never takes itself.
    static func accepts(_ item: MenuDropItem, intoPlaylist playlistID: UUID) -> Bool {
        switch item {
        case let .subject(subject):
            hasSongs(subject) && subject.playlistID != playlistID
        case .audioFile, .folder, .playlistFile:
            true
        case .unsupported:
            false
        }
    }

    /// Subjects that stand for songs: a song, a queue row, a lyric line, a
    /// download, an album, an artist, a playlist or a selection of them.
    static func hasSongs(_ subject: MenuSubject) -> Bool {
        switch subject {
        case .song, .queueItem, .lyricLine, .download, .album, .artist, .playlist, .selection:
            true
        case .page, .searchHistory:
            false
        }
    }

    /// One subject per album, artist, playlist or song of a selection, so
    /// each is read on its own.
    static func expanded(_ subjects: [MenuSubject]) -> [MenuSubject] {
        subjects.flatMap { subject -> [MenuSubject] in
            guard case let .selection(selection) = subject else {
                return [subject]
            }
            return switch selection {
            case let .songs(songs): songs.map(MenuSubject.song)
            case let .albums(albums): albums.map(MenuSubject.album)
            case let .artists(artists): artists.map(MenuSubject.artist)
            case let .playlists(ids): ids.map(MenuSubject.playlist)
            }
        }
    }

    // MARK: Drag items

    /// What a dragged subject offers outside the app as text: a song's or
    /// an album's title and artist, an artist's or a playlist's name.
    static func text(for subject: MenuSubject, playlistName: String? = nil) -> String? {
        switch subject {
        case let .song(song), let .queueItem(_, song):
            songText(song)
        case let .lyricLine(line):
            line.text.isEmpty ? songText(line.song) : line.text
        case let .album(album):
            album.artistName.isEmpty ? album.title : "\(album.title) — \(album.artistName)"
        case let .artist(artist):
            artist.name
        case .playlist:
            playlistName
        case .download, .selection, .page, .searchHistory:
            nil
        }
    }

    private static func songText(_ song: SongRef) -> String {
        song.artistName.isEmpty ? song.title : "\(song.title) — \(song.artistName)"
    }

    /// The file a song is dragged out as: "Artist - Title.ext", the name
    /// Export gives it.
    static func fileName(for song: SongRef, fileExtension: String) -> String {
        let base = [sanitizeDisplayFileName(song.artistName), sanitizeDisplayFileName(song.title)]
            .filter { !$0.isEmpty }
            .joined(separator: " - ")
            .nilIfEmpty ?? sanitizeDisplayFileName(song.trackID, fallback: "Unknown")
        return fileExtension.isEmpty ? base : "\(base).\(fileExtension)"
    }

    /// The subject a dragged row stands for. A lyric line is dragged as
    /// its song.
    static func dragSubject(_ subject: MenuSubject) -> MenuSubject? {
        switch subject {
        case let .lyricLine(line): .song(line.song)
        case .page, .searchHistory, .selection: nil
        default: subject
        }
    }

    // MARK: Drop results

    /// The playlist page's gap for a drop at `row` of its songs section, or
    /// before the first song (`row` nil above the songs) or after the last
    /// (`row` past them).
    static func insertionIndex(row: Int?, songCount: Int) -> Int {
        guard let row else {
            return 0
        }
        return max(0, min(row, songCount))
    }

    /// The gap, in the list before the move, that a row moved from
    /// `source` to `destination` (indexes of the list after the move, as
    /// a table reports a move) goes into: moving down passes the row
    /// itself, so its gap is one further.
    static func insertionIndex(movingRowFrom source: Int, to destination: Int) -> Int {
        destination > source ? destination + 1 : destination
    }
}
