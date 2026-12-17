//
//  MenuCatalogue+Remove.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

extension MenuCatalogue {
    static let removeActions: [MenuAction] = [
        MenuAction(
            id: .removeFromPlaylist,
            group: .remove,
            title: MenuAction.fixed(String(localized: "Remove from Playlist")),
            shortTitle: String(localized: "Remove"),
            symbol: MenuAction.fixed("minus.circle"),
            isDestructive: true,
            availability: { facts, request in
                let songs = facts.songs(of: request.subject)
                guard request.subject.isSingleSong, request.place.playlistID != nil, songs.count == 1,
                      songs.first?.entryID != nil
                else {
                    return .hidden
                }
                return .shown
            },
            confirmation: { facts, subject in
                let title = facts.songs(of: subject).first?.title ?? ""
                // Titled and confirmed with the action's name, as the
                // app's other alerts are (L1).
                return MenuConfirmation(
                    title: String(localized: "Remove from Playlist"),
                    message: String(localized: "Remove \"\(title)\" from this playlist?"),
                    confirmTitle: String(localized: "Remove from Playlist"),
                )
            },
            perform: { invocation in
                guard let song = invocation.songs.first, let playlistID = invocation.place.playlistID else { return }
                invocation.performer.removeFromPlaylist(song, playlistID: playlistID)
            },
        ),
        MenuAction(
            id: .removeFromQueue,
            group: .remove,
            title: MenuAction.fixed(String(localized: "Remove from Queue")),
            shortTitle: String(localized: "Remove"),
            symbol: MenuAction.fixed("text.badge.minus"),
            isDestructive: true,
            needs: [.queue],
            availability: { facts, request in
                // The playing row and the ones after it; played rows stay
                // as history.
                guard let index = request.subject.queueIndex, let playerIndex = facts.playerIndex else {
                    return .hidden
                }
                return index >= playerIndex ? .shown : .hidden
            },
            perform: { invocation in
                guard let index = invocation.subject.queueIndex else { return }
                invocation.performer.removeFromQueue(at: index)
            },
        ),
        MenuAction(
            id: .cancelDownload,
            group: .remove,
            title: MenuAction.fixed(String(localized: "Cancel Download")),
            shortTitle: String(localized: "Cancel"),
            symbol: MenuAction.fixed("xmark.circle"),
            isDestructive: true,
            needs: [.downloadTasks],
            availability: { facts, request in
                guard case let .download(trackID) = request.subject else {
                    return .hidden
                }
                return facts.downloadTasks[trackID] == nil ? .hidden : .shown
            },
            perform: { invocation in
                guard case let .download(trackID) = invocation.subject else { return }
                invocation.performer.cancelDownload(trackID: trackID)
            },
        ),
        MenuAction(
            id: .deleteFromLibrary,
            group: .remove,
            title: MenuAction.fixed(String(localized: "Delete from Library")),
            shortTitle: String(localized: "Delete"),
            symbol: MenuAction.fixed("trash"),
            isDestructive: true,
            needs: [.downloaded],
            readsListSongs: true,
            availability: { facts, request in
                // Never the playing song from the mini player or Now
                // Playing; elsewhere any song with a file. A library
                // album has its files; a server album has none to delete.
                guard !request.place.showsPlayingSong else {
                    return .hidden
                }
                switch request.subject {
                case let .album(album):
                    return album.origin == .library ? .shown : .hidden
                case .artist, .playlist:
                    return .hidden
                case let .selection(selection):
                    // Library rows: songs and albums, never artists or
                    // playlists. An album page's selection may hold songs
                    // not downloaded; with none downloaded there is
                    // nothing to delete.
                    switch selection {
                    case let .songs(songs): return MenuAction.libraryRows(songs).isEmpty ? .hidden : .shown
                    case let .albums(albums): return albums.isEmpty ? .hidden : .shown
                    case .artists, .playlists: return .hidden
                    }
                default:
                    return MenuAction.songList(facts, request) == .shown
                        && facts.songs(of: request.subject).contains(where: facts.isDownloaded) ? .shown : .hidden
                }
            },
            confirmation: { facts, subject in
                if let selection = subject.selection {
                    return MenuAction.deleteSelectionConfirmation(facts, selection)
                }
                if case let .album(album) = subject {
                    // The songs it deletes: every library row of the album,
                    // a file missing or not (review-p3 M5). Titled like its
                    // button, as the song's is (L1).
                    let count = MenuAction.songsToDelete(facts, subject).count
                    return MenuConfirmation(
                        title: String(localized: "Delete from Library"),
                        message: count == 1
                            ? String(localized: "Delete \"\(album.title)\" and its song? This cannot be undone.")
                            : String(localized: "Delete \"\(album.title)\" and its \(count) songs? This cannot be undone."),
                        confirmTitle: String(localized: "Delete from Library"),
                    )
                }
                let title = facts.songs(of: subject).first?.title ?? ""
                return MenuConfirmation(
                    title: String(localized: "Delete from Library"),
                    message: String(localized: "Delete \"\(title)\" from your library? This cannot be undone."),
                    confirmTitle: String(localized: "Delete from Library"),
                )
            },
            perform: { invocation in
                invocation.performer.deleteFromLibrary(MenuAction.songsToDelete(invocation.facts, invocation.subject))
            },
        ),
    ]
}

extension MenuAction {
    /// What Delete from Library removes: selected rows and a library
    /// album's rows are all library songs, so every one goes, even one
    /// whose file is missing, and an album leaves the Albums tab. A song
    /// goes when it has a file.
    static func songsToDelete(_ facts: MenuFacts, _ subject: MenuSubject) -> [SongRef] {
        if case let .selection(.songs(songs)) = subject {
            return libraryRows(songs)
        }
        let songs = facts.songs(of: subject)
        if subject.selection != nil {
            return songs
        }
        if case let .album(album) = subject, album.origin == .library {
            return songs
        }
        return songs.filter(facts.isDownloaded)
    }

    /// The alert counts what goes: the selected songs, or every song of the
    /// selected albums, read before it shows (the same songs Delete
    /// removes).
    static func deleteSelectionConfirmation(_ facts: MenuFacts, _ selection: MenuSelection) -> MenuConfirmation {
        let songs = songsToDelete(facts, .selection(selection))
        if case let .songs(selected) = selection, facts.loaded.contains(.freedBytes) {
            return deleteDownloadedSongsConfirmation(deleting: songs.count, of: selected, freedBytes: facts.freedBytes)
        }
        let message = switch selection {
        case let .albums(albums) where albums.count == 1:
            songs.count == 1
                ? String(localized: "Delete \"\(albums[0].title)\" and its song? This cannot be undone.")
                : String(localized: "Delete \"\(albums[0].title)\" and its \(songs.count) songs? This cannot be undone.")
        case let .albums(albums):
            String(localized: "Delete \(albums.count) albums and their \(songs.count) songs? This cannot be undone.")
        default:
            songs.count == 1
                ? String(localized: "Delete \"\(songs.first?.title ?? "")\" from your library? This cannot be undone.")
                : String(localized: "Delete \(songs.count) songs from your library? This cannot be undone.")
        }
        return MenuConfirmation(
            title: String(localized: "Delete from Library"),
            message: message,
            confirmTitle: String(localized: "Delete from Library"),
        )
    }

    /// Selected songs: how many downloaded songs go and the space their
    /// files free, measured when Delete was picked. Selected songs that
    /// are not downloaded stay, and the alert says so.
    static func deleteDownloadedSongsConfirmation(
        deleting count: Int,
        of selected: [SongRef],
        freedBytes: Int64,
    ) -> MenuConfirmation {
        let size = ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .file)
        let kept = Set(selected.map(\.trackID)).count - count
        let message = switch kept {
        case ...0:
            String(localized: "This frees \(size). This cannot be undone.")
        case 1:
            String(localized: "This frees \(size). The selected song that is not downloaded stays. This cannot be undone.")
        default:
            String(localized: "This frees \(size). The \(kept) selected songs that are not downloaded stay. This cannot be undone.")
        }
        return MenuConfirmation(
            title: count == 1
                ? String(localized: "Delete 1 Downloaded Song?")
                : String(localized: "Delete \(count) Downloaded Songs?"),
            message: message,
            confirmTitle: String(localized: "Delete from Library"),
        )
    }

    /// The selected songs that are library rows, each once. A row of the
    /// Songs tab always is; an album page's row is when it was downloaded
    /// (it carries its file's path), so a song only on the server is never
    /// exported or deleted.
    static func libraryRows(_ songs: [SongRef]) -> [SongRef] {
        var seen = Set<String>()
        return songs.filter { $0.relativePath != nil && seen.insert($0.trackID).inserted }
    }

    /// Delete on selected songs measures their files before it asks.
    static func measuresFreedBytes(_ id: MenuActionID, _ subject: MenuSubject) -> Bool {
        guard id == .deleteFromLibrary, case .selection(.songs) = subject else {
            return false
        }
        return true
    }
}
