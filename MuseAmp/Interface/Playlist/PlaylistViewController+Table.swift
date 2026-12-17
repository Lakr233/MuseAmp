//
//  PlaylistViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

extension PlaylistViewController {
    /// The playlist's menu over a preview of its page. The configuration
    /// names the row by its playlist, so the preview and a tap on it find
    /// that playlist wherever the list moved meanwhile (B12).
    func buildContextMenuConfiguration(for item: LibraryListItem, at _: IndexPath) -> UIContextMenuConfiguration? {
        guard let id = UUID(uuidString: item.identifier), playlistsByID[id] != nil else { return nil }
        return menus.contextMenu(
            .playlist(id),
            rowKey: item.identifier,
            previewProvider: { [weak self] in
                self?.makePlaylistDetailViewController(for: id)
            },
        )
    }

    /// Delete Playlist, which asks first; Liked Songs has no swipe.
    func buildTrailingSwipeActions(for item: LibraryListItem) -> UISwipeActionsConfiguration? {
        guard !isEditing, let id = UUID(uuidString: item.identifier), playlistsByID[id] != nil else { return nil }
        return menus.trailingSwipe(.playlist(id))
    }

    func openPlaylistDetail(for playlistID: UUID) {
        navigationController?.pushViewController(makePlaylistDetailViewController(for: playlistID), animated: true)
    }

    func makePlaylistDetailViewController(for playlistID: UUID) -> PlaylistDetailViewController {
        PlaylistDetailViewController(playlistID: playlistID, environment: environment)
    }

    /// The playlist a context menu was opened on, from its row key.
    static func playlistID(of configuration: UIContextMenuConfiguration) -> UUID? {
        MenuItemID(identifier: configuration.identifier)?.rowKey.flatMap(UUID.init(uuidString:))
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
