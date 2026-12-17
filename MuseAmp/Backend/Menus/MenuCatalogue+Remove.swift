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
            // Select mode's Delete on the Edit menu (`MenuCommands`).
            key: .delete,
            needs: [.downloaded],
            readsListSongs: true,
            availability: { facts, request in
                // Never the playing song from the mini player or Now
                // Playing; elsewhere any song with a file. A library
                // album has its rows; a server album shows it when any of
                // its songs is on this device, and deletes those only.
                guard !request.place.showsPlayingSong else {
                    return .hidden
                }
                switch request.subject {
                case let .album(album) where album.origin == .library:
                    return .shown
                case .album:
                    return MenuAction.songsToDelete(facts, request.subject).isEmpty ? .hidden : .shown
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
            confirmation: MenuAction.deleteConfirmation,
            perform: { invocation in
                invocation.performer.deleteFromLibrary(MenuAction.songsToDelete(invocation.facts, invocation.subject))
            },
        ),
    ]
}

extension MenuAction {
    /// What Delete from Library removes: the library rows. A row of the
    /// library carries its file's path, so it goes even when the file is
    /// missing (review-p3 M5), and an album of the Albums tab leaves it
    /// whole. A song only on the server never goes: an album page that is
    /// partly downloaded, or a server album, deletes the downloaded songs
    /// only, and the rest stay in Up Next (review-p4 H1). Selected albums
    /// are library rows.
    static func songsToDelete(_ facts: MenuFacts, _ subject: MenuSubject) -> [SongRef] {
        if case let .selection(.songs(songs)) = subject {
            return libraryRows(songs)
        }
        let songs = facts.songs(of: subject)
        if subject.selection != nil {
            return songs
        }
        return songs.filter { $0.relativePath != nil || facts.isDownloaded($0) }
    }

    /// Every Delete from Library alert, built here only: titled and
    /// confirmed with the action's name (L1), counting the songs it
    /// removes (the ones `songsToDelete` returns). One that removes more
    /// than one song adds the space their files free, when it was measured
    /// in time (`FactKind.freedBytes`); otherwise the alert shows without it.
    static func deleteConfirmation(_ facts: MenuFacts, _ subject: MenuSubject) -> MenuConfirmation {
        let songs = songsToDelete(facts, subject)
        let deleteTitle = String(localized: "Delete from Library")
        var confirmation = switch subject {
        case let .selection(.songs(selected)):
            downloadedSongsConfirmation(deleting: songs.count, keeping: Set(selected.map(\.trackID)).count - songs.count)
        case let .selection(.albums(albums)) where albums.count == 1:
            MenuConfirmation(title: deleteTitle, message: albumMessage(albums[0].title, songCount: songs.count), confirmTitle: deleteTitle)
        case let .selection(.albums(albums)):
            MenuConfirmation(
                title: deleteTitle,
                message: String(localized: "Delete \(albums.count) albums and their \(songs.count) songs? This cannot be undone."),
                confirmTitle: deleteTitle,
            )
        case let .album(album) where album.origin == .library && songs.count == facts.songs(of: subject).count:
            // Every row goes, so the album leaves the library.
            MenuConfirmation(title: deleteTitle, message: albumMessage(album.title, songCount: songs.count), confirmTitle: deleteTitle)
        case .album:
            // A server album stays; its downloaded songs go.
            downloadedSongsConfirmation(deleting: songs.count, keeping: 0)
        default:
            MenuConfirmation(
                title: deleteTitle,
                message: String(localized: "Delete \"\(songs.first?.title ?? "")\" from your library? This cannot be undone."),
                confirmTitle: deleteTitle,
            )
        }
        if songs.count > 1, facts.loaded.contains(.freedBytes) {
            let size = ByteCountFormatter.string(fromByteCount: facts.freedBytes, countStyle: .file)
            confirmation.message += "\n" + String(localized: "This frees \(size).")
        }
        return confirmation
    }

    private static func albumMessage(_ title: String, songCount: Int) -> String {
        songCount == 1
            ? String(localized: "Delete \"\(title)\" and its song? This cannot be undone.")
            : String(localized: "Delete \"\(title)\" and its \(songCount) songs? This cannot be undone.")
    }

    /// Downloaded songs leave while the rest stay listed: an album page's
    /// selection, a server album. Selected songs not downloaded stay, and
    /// the alert says so.
    private static func downloadedSongsConfirmation(deleting count: Int, keeping kept: Int) -> MenuConfirmation {
        let message = switch kept {
        case ...0:
            String(localized: "This cannot be undone.")
        case 1:
            String(localized: "The selected song that is not downloaded stays. This cannot be undone.")
        default:
            String(localized: "The \(kept) selected songs that are not downloaded stay. This cannot be undone.")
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

    /// Delete from Library measures the files before it asks when it
    /// removes more than one song.
    static func measuresFreedBytes(_ id: MenuActionID, _ facts: MenuFacts, _ subject: MenuSubject) -> Bool {
        id == .deleteFromLibrary && songsToDelete(facts, subject).count > 1
    }
}
