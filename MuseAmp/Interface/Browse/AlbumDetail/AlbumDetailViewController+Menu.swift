//
//  AlbumDetailViewController+Menu.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

// MARK: - The page's "…"

extension AlbumDetailViewController {
    /// The album's menu (plan §4.5), from the host: a library album when
    /// one of its songs is on this device, so Export and Delete show.
    var albumMenuSubject: MenuSubject {
        .album(AlbumRef(
            id: album.id.nilIfEmpty ?? reference.albumID ?? "",
            title: album.attributes.name,
            artistName: album.attributes.artistName,
            origin: model.downloadedSongIDs.isEmpty ? .catalog : .library,
        ))
    }

    /// The songs the page shows, so the menu needs no read of its own;
    /// nil while they load, and the menu reads them itself.
    var knownAlbumSongs: @MainActor () -> [SongRef]? {
        { [weak self] in
            guard let self, !tracks.isEmpty else { return nil }
            return albumSongs()
        }
    }

    /// Always enabled, created once: what applies shows while the songs
    /// load (plan §8.2).
    func makePageButton() -> UIBarButtonItem {
        menus.pageButton(
            .album(AlbumRef(album)),
            subject: { [weak self] in self?.albumMenuSubject },
            knownSongs: knownAlbumSongs,
        )
    }

    /// Play and Shuffle in the header do what the menu's do.
    func playFromHeader(shuffle: Bool) {
        menus.performFirstOffered([shuffle ? .shuffle : .play], on: albumMenuSubject, knownSongs: knownAlbumSongs)
    }

    /// The selected rows' songs, in album order, read when the selection's
    /// "…" or a selected row's menu opens. A downloaded row carries its
    /// file, which tells the host what Export and Delete act on.
    func currentSelection() -> MenuSelection? {
        guard isEditing else { return nil }
        let selected = (tableView.indexPathsForSelectedRows ?? []).sorted()
        return .songs(selected.compactMap(songRef(at:)))
    }
}

// MARK: - Select mode

/// The album page's "…" offers Select, and a two-finger pan over the songs
/// starts it; what the selection's menu does is the host's (plan §4.8).
extension AlbumDetailViewController: MenuPageHandling {
    var menuPageFact: MenuPageFact {
        MenuPageFact(itemCount: rows.count)
    }

    func menuPageSongs() async -> [SongRef] {
        albumSongs()
    }

    func performPageCommand(_ command: MenuPageCommand) {
        switch command {
        case .select:
            setEditing(true, animated: true)
        case .selectAll:
            if !isEditing {
                setEditing(true, animated: true)
            }
            for item in dataSource.snapshot().itemIdentifiers {
                guard case .track = item, let indexPath = dataSource.indexPath(for: item) else { continue }
                tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
            }
            menus.selectionDidChange()
        case .endSelecting:
            guard isEditing else { return }
            setEditing(false, animated: true)
        case .sort, .toggleReorder, .showCover, .changeCover, .regenerateCover:
            break
        }
    }
}

/// Edit › Select All (⌘A) and Delete (⌫) in Select mode: the menu bar plans
/// `currentSelection()` with `menus`, as the selection "…" does.
extension AlbumDetailViewController: MenuSelectionCommandTarget {}
