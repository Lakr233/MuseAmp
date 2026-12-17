//
//  PlaylistDetailViewController+Menu.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

// MARK: - The page's "…"

extension PlaylistDetailViewController {
    /// The playlist's menu (plan §4.6) from the host, planned each time it
    /// opens; the button itself stays, so an open menu is never closed.
    func configureOptionsMenu() {
        menus.pageHandler = self
        navigationItem.rightBarButtonItem = menus.pageButton(.playlist(playlistID))
    }

    func showCoverPreview() {
        guard let playlist else { return }

        if let coverData = playlist.coverImageData, let image = UIImage(data: coverData) {
            coverPreviewPresenter.present(image: image, fileName: "\(playlist.name) Cover")
            return
        }
        guard !playlist.songs.isEmpty else { return }

        Task { @MainActor [weak self, playlist] in
            guard let self else { return }
            let image = await generatedCoverImage(for: playlist, sideLength: 1200)
            guard !Task.isCancelled, let image else { return }
            coverPreviewPresenter.present(image: image, fileName: "\(playlist.name) Cover")
        }
    }

    func showImagePicker() {
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.allowsEditing = true
        picker.delegate = self
        present(picker, animated: true)
    }
}

// MARK: - MenuPageHandling

/// Reorder mode and the cover are the page's own; every other action in its
/// "…" is the host's.
extension PlaylistDetailViewController: MenuPageHandling {
    var menuPageFact: MenuPageFact {
        MenuPageFact(
            itemCount: playlist?.songs.count ?? 0,
            isReordering: isEditing,
            hasCover: headerArtworkImage != nil,
            canRegenerateCover: playlist.map { $0.coverImageData == nil && !$0.songs.isEmpty } ?? false,
        )
    }

    func menuPageSongs() async -> [SongRef] {
        playlistSongs()
    }

    func performPageCommand(_ command: MenuPageCommand) {
        switch command {
        case .toggleReorder:
            setEditing(!isEditing, animated: true)
        case .showCover:
            showCoverPreview()
        case .changeCover:
            showImagePicker()
        case .regenerateCover:
            guard let playlist, !playlist.songs.isEmpty else { return }
            loadGeneratedHeaderCover(for: playlist, invalidateCache: true)
        case .select, .selectAll, .endSelecting, .sort:
            AppLog.warning(self, "performPageCommand \(command) not on the playlist page")
        }
    }
}
