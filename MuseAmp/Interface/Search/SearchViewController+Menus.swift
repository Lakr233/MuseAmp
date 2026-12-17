//
//  SearchViewController+Menus.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import SubsonicClientKit
import UIKit

extension SearchViewController {
    /// The row's menu as its long press shows it.
    func contextMenu(for row: SearchRow) -> UIMenu? {
        menuSubject(for: row).map { menus.menu(for: $0, playContext: playContext(for: row)) }
    }

    /// What a row's menu is about. A lyric row is a line of its song: Play
    /// from Here and Copy Line lead its menu. A server artist has no songs
    /// here, so its menu is Copy Artist Name.
    func menuSubject(for row: SearchRow) -> MenuSubject? {
        switch row {
        case let .song(hit):
            .song(SongRef(hit.track))
        case let .lyrics(hit):
            .lyricLine(lyricLine(hit.track, hit.best))
        case let .lyricsPassage(track, passage):
            .lyricLine(lyricLine(track, passage))
        case let .serverSong(hit):
            .song(SongRef(hit.song))
        case let .album(hit):
            .album(AlbumRef(hit.album))
        case let .artist(hit):
            .artist(hit.artist)
        case let .playlist(hit):
            .playlist(hit.playlistID)
        case let .serverAlbum(hit):
            .album(AlbumRef(hit.album))
        case let .serverArtist(hit):
            .artist(hit.artist)
        case .moreLyrics:
            nil
        }
    }

    private func lyricLine(_ track: AudioTrackRecord, _ passage: LyricsPassage) -> LyricLineRef {
        LyricLineRef(song: SongRef(track), time: passage.startTime, text: passage.copyText)
    }

    /// The songs Play plays within, as a tap does: the songs section for a
    /// song, the lyrics section for a lyric row.
    func playContext(for row: SearchRow) -> (@MainActor () -> [SongRef])? {
        switch row {
        case .song:
            { [weak self] in self?.shownSongs(in: .songs) ?? [] }
        case .lyrics, .lyricsPassage:
            { [weak self] in self?.shownSongs(in: .lyrics) ?? [] }
        default:
            nil
        }
    }

    /// Opening from a menu keeps the query, as opening a row does.
    func configureMenus() {
        menus.onOpen = { [weak self] destination in
            guard let self else { return }
            session.commit()
            dismissKeyboard()
            menus.navigator.open(destination)
        }
        // On iPad, Share Playlist points at the row.
        menus.shareAnchor = { [weak self] subject in
            guard let self, let id = subject.playlistID,
                  let indexPath = resultsDataSource.indexPath(for: .row(.playlist(id)))
            else { return nil }
            return resultsTableView.cellForRow(at: indexPath)
        }
    }

    func historyMenu(for query: String) -> UIMenu {
        UIMenu(children: [
            UIAction(
                title: String(localized: "Delete"),
                image: UIImage(systemName: "trash"),
                attributes: .destructive,
            ) { [weak self] _ in self?.session.removeHistory(query) },
        ])
    }
}
