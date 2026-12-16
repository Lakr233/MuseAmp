//
//  PlaylistViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

extension PlaylistViewController {
    func buildContextMenuConfiguration(for item: LibraryListItem, at indexPath: IndexPath) -> UIContextMenuConfiguration? {
        guard let id = UUID(uuidString: item.identifier), playlistsByID[id] != nil else { return nil }
        return UIContextMenuConfiguration(
            identifier: indexPath as NSIndexPath,
            previewProvider: { [weak self] in
                self?.makePlaylistDetailViewController(for: id)
            },
        ) { [weak self] _ in
            self?.contextMenu(for: id)
        }
    }

    func openPlaylistDetail(for playlistID: UUID) {
        navigationController?.pushViewController(makePlaylistDetailViewController(for: playlistID), animated: true)
    }

    func makePlaylistDetailViewController(for playlistID: UUID) -> PlaylistDetailViewController {
        PlaylistDetailViewController(playlistID: playlistID, environment: environment)
    }

    func contextMenu(for playlistID: UUID) -> UIMenu? {
        playlistContextMenuProvider.menu(
            playlistProvider: { [weak self] in self?.store.playlist(for: playlistID) },
            onOpen: { [weak self] playlist in self?.openPlaylistDetail(for: playlist.id) },
            onImport: { [weak self] in self?.playlistTransferCoordinator.presentImportPicker() },
            onShare: { [weak self] playlist in self?.playlistTransferCoordinator.share(playlist: playlist) },
            onDidChange: { [weak self] in self?.reloadPlaylists() },
        )
    }
}

// MARK: - Subtitle Helpers

extension PlaylistViewController {
    func playlistSubtitle(for playlist: Playlist) -> String {
        [
            playlistArtistSummary(from: uniqueArtistNames(for: playlist)) ?? "",
            LibrarySummaryText.songsAndDuration(of: playlist.songs),
        ].joinedForDisplay
    }

    private func uniqueArtistNames(for playlist: Playlist) -> [String] {
        var seen = Set<String>()
        return playlist.songs.compactMap { song in
            let name = song.artistName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            guard seen.insert(key).inserted else { return nil }
            return name
        }
    }

    private func playlistArtistSummary(from artists: [String]) -> String? {
        switch artists.count {
        case 0:
            nil
        case 1:
            artists[0]
        case 2:
            artists.joined(separator: ", ")
        default:
            String(localized: "\(artists.prefix(2).joined(separator: ", ")) + \(artists.count - 2) artists")
        }
    }
}
