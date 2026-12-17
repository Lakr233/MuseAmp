//
//  PlaylistDetailViewController+Menu.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

extension PlaylistDetailViewController {
    /// The menu is built each time it opens. Replacing the button whenever
    /// the playlist changed would close a menu that is open.
    func configureOptionsMenu() {
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak self] completion in
                    completion(self?.buildOptionsMenu().children ?? [])
                },
            ]),
        )
    }

    func buildOptionsMenu() -> UIMenu {
        var sections: [UIMenuElement] = []

        if let playbackSection = MenuSectionProvider.inline(
            menus.playback.listPrimaryActions(
                tracksProvider: { [weak self] in self?.playlistPlaybackTracks() ?? [] },
                sourceProvider: { [weak self] in .playlist(self?.playlistID ?? UUID()) },
            ),
        ) {
            sections.append(playbackSection)
        }

        var playlistActions: [UIMenuElement] = [
            UIAction(
                title: String(localized: "Share Playlist"),
                image: UIImage(systemName: "square.and.arrow.up"),
            ) { [weak self] _ in
                guard let self, let playlist else { return }
                playlistTransferCoordinator.share(
                    playlist: playlist,
                    barButtonItem: navigationItem.rightBarButtonItem,
                )
            },
        ]
        if playlist?.isLikedSongsPlaylist != true {
            playlistActions.append(UIAction(
                title: String(localized: "Rename"),
                image: UIImage(systemName: "pencil"),
            ) { [weak self] _ in
                self?.showRenameAlert()
            })
        }
        if let renameSection = MenuSectionProvider.inline(playlistActions) {
            sections.append(renameSection)
        }

        if let coverSection = MenuSectionProvider.inline([buildCoverMenu()]) {
            sections.append(coverSection)
        }

        if let downloadSection = buildDownloadSection() {
            sections.append(downloadSection)
        }

        if let refreshSection = MenuSectionProvider.inline([
            UIAction(
                title: String(localized: "Refresh"),
                image: UIImage(systemName: "arrow.clockwise"),
            ) { [weak self] _ in
                self?.refreshPlaylistSongs()
            },
        ]) {
            sections.append(refreshSection)
        }

        var organizeActions: [UIMenuElement] = [
            UIAction(
                title: isEditing ? String(localized: "Done") : String(localized: "Reorder Songs"),
                image: UIImage(systemName: isEditing ? "checkmark" : "arrow.up.arrow.down"),
            ) { [weak self] _ in
                guard let self else { return }
                setEditing(!isEditing, animated: true)
            },
        ]
        if store.duplicateSongCount(in: playlistID) > 0 {
            organizeActions.append(UIAction(
                title: String(localized: "Remove Duplicates"),
                image: UIImage(systemName: "rectangle.stack.badge.minus"),
            ) { [weak self] _ in
                self?.confirmRemoveDuplicateSongs()
            })
        }
        if let organizeSection = MenuSectionProvider.inline(organizeActions) {
            sections.append(organizeSection)
        }

        return UIMenu(children: sections)
    }

    func buildCoverMenu() -> UIMenu {
        let canPreviewCover = headerArtworkImage != nil
        let canRegenerateCover = playlist.map { $0.coverImageData == nil && !$0.songs.isEmpty } ?? false

        var children: [UIMenuElement] = [
            UIAction(
                title: String(localized: "Show Cover"),
                image: UIImage(systemName: "photo.on.rectangle"),
                attributes: canPreviewCover ? [] : .disabled,
            ) { [weak self] _ in
                self?.showCoverPreview()
            },
            UIAction(
                title: String(localized: "Change Cover"),
                image: UIImage(systemName: "photo"),
            ) { [weak self] _ in
                self?.showImagePicker()
            },
        ]

        if canRegenerateCover {
            children.append(UIAction(
                title: String(localized: "Regenerate Cover"),
                image: UIImage(systemName: "arrow.triangle.2.circlepath"),
            ) { [weak self] _ in
                guard let self, let playlist, !playlist.songs.isEmpty else { return }
                loadGeneratedHeaderCover(for: playlist, invalidateCache: true)
            })
        }

        return UIMenu(
            title: String(localized: "Cover"),
            image: UIImage(systemName: "photo.stack"),
            children: children,
        )
    }

    func buildDownloadSection() -> UIMenu? {
        guard let playlist, !playlist.songs.isEmpty else { return nil }
        let allDownloaded = playlist.songs.allSatisfy { environment.downloadStore.isDownloaded(trackID: $0.trackID) }
        let action = DownloadMenuProvider.downloadAllAction(allDownloaded: allDownloaded) { [weak self] in
            Task { await self?.downloadAllSongs() }
        }
        return MenuSectionProvider.inline([action])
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
}
