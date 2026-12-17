//
//  PlaylistContextMenuProvider.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

final class PlaylistContextMenuProvider {
    private let playlistStore: PlaylistStore
    private weak var viewController: UIViewController?

    init(playlistStore: PlaylistStore, viewController: UIViewController? = nil) {
        self.playlistStore = playlistStore
        self.viewController = viewController
    }

    func menu(
        playlistProvider: @escaping () -> Playlist?,
        onOpen: ((Playlist) -> Void)? = nil,
        onImport: (() -> Void)? = nil,
        onShare: ((Playlist) -> Void)? = nil,
        onDidChange: (() -> Void)? = nil,
    ) -> UIMenu {
        let deferred = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self, let playlist = playlistProvider() else {
                completion([])
                return
            }

            let isLiked = playlist.isLikedSongsPlaylist

            var primaryActions: [UIMenuElement] = []

            if let onOpen {
                primaryActions.append(UIAction(
                    title: String(localized: "Open"),
                    image: UIImage(systemName: "arrow.right.circle"),
                ) { _ in
                    guard let playlist = playlistProvider() else { return }
                    onOpen(playlist)
                })
            }

            if let onImport {
                primaryActions.append(UIAction(
                    title: String(localized: "Import Playlist"),
                    image: UIImage(systemName: "square.and.arrow.down"),
                ) { _ in
                    onImport()
                })
            }

            if let onShare {
                primaryActions.append(UIAction(
                    title: String(localized: "Share Playlist"),
                    image: UIImage(systemName: "square.and.arrow.up"),
                ) { _ in
                    guard let playlist = playlistProvider() else { return }
                    onShare(playlist)
                })
            }

            if !isLiked {
                primaryActions.append(UIAction(
                    title: String(localized: "Rename"),
                    image: UIImage(systemName: "pencil"),
                ) { [weak self] _ in
                    self?.presentRenameAlert(playlistProvider: playlistProvider, onDidChange: onDidChange)
                })
            }

            primaryActions.append(UIAction(
                title: String(localized: "Duplicate"),
                image: UIImage(systemName: "plus.square.on.square"),
            ) { [weak self] _ in
                guard let self, let playlist = playlistProvider() else { return }
                if playlistStore.duplicatePlaylist(id: playlist.id) != nil {
                    onDidChange?()
                }
            })

            var organizeElements: [UIMenuElement] = []

            let mergeTargets = playlistStore.playlists.filter { $0.id != playlist.id }
            if !playlist.songs.isEmpty, !mergeTargets.isEmpty {
                let mergeActions: [UIAction] = mergeTargets.map { target in
                    UIAction(
                        title: target.name,
                        image: UIImage(systemName: "music.note.list"),
                    ) { [weak self] _ in
                        guard let playlist = playlistProvider() else { return }
                        self?.playlistStore.mergeSongs(from: playlist.id, into: target.id)
                    }
                }
                organizeElements.append(UIMenu(
                    title: String(localized: "Merge Into…"),
                    image: UIImage(systemName: "arrow.triangle.merge"),
                    children: mergeActions,
                ))
            }

            if playlistStore.duplicateSongCount(in: playlist.id) > 0 {
                organizeElements.append(UIAction(
                    title: String(localized: "Remove Duplicates"),
                    image: UIImage(systemName: "rectangle.stack.badge.minus"),
                ) { [weak self] _ in
                    self?.presentRemoveDuplicatesAlert(playlistProvider: playlistProvider)
                })
            }

            var destructiveActions: [UIMenuElement] = []

            if !playlist.songs.isEmpty {
                destructiveActions.append(UIAction(
                    title: String(localized: "Clear"),
                    image: UIImage(systemName: "xmark.circle"),
                    attributes: .destructive,
                ) { [weak self] _ in
                    self?.presentClearSongsAlert(
                        playlistProvider: playlistProvider,
                        onDidChange: onDidChange,
                    )
                })
            }

            if !isLiked {
                destructiveActions.append(UIAction(
                    title: String(localized: "Delete"),
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive,
                ) { [weak self] _ in
                    self?.presentDeleteAlert(playlistProvider: playlistProvider, onDidChange: onDidChange)
                })
            }

            let sections: [UIMenuElement] = [
                primaryActions,
                organizeElements,
                [makeCopyMenu(for: playlist)],
                destructiveActions,
            ].compactMap(MenuSectionProvider.inline)

            completion(sections)
        }

        return UIMenu(children: [deferred])
    }

    private func presentRenameAlert(
        playlistProvider: @escaping () -> Playlist?,
        onDidChange: (() -> Void)?,
    ) {
        guard let viewController, let playlist = playlistProvider() else {
            return
        }

        TextInputAlertPresenter.present(
            on: viewController,
            title: String(localized: "Rename Playlist"),
            message: String(localized: "Enter a new name for this playlist."),
            placeholder: String(localized: "Playlist Name"),
            text: playlist.name,
        ) { [weak self] name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return
            }

            self?.playlistStore.renamePlaylist(id: playlist.id, name: trimmed)
            guard self?.playlistStore.playlist(for: playlist.id) != nil else {
                return
            }
            onDidChange?()
        }
    }

    private func presentDeleteAlert(
        playlistProvider: @escaping () -> Playlist?,
        onDidChange: (() -> Void)?,
    ) {
        guard let viewController, let playlist = playlistProvider() else {
            return
        }

        ConfirmationAlertPresenter.present(
            on: viewController,
            title: String(localized: "Delete Playlist"),
            message: String(localized: "Delete \"\(playlist.name)\"? This cannot be undone."),
            confirmTitle: String(localized: "Delete"),
            confirmStyle: .destructive,
        ) { [weak self] in
            self?.playlistStore.deletePlaylist(id: playlist.id)
            onDidChange?()
        }
    }

    private func presentRemoveDuplicatesAlert(playlistProvider: @escaping () -> Playlist?) {
        guard let viewController, let playlist = playlistProvider() else {
            return
        }

        let duplicateCount = playlistStore.duplicateSongCount(in: playlist.id)
        guard duplicateCount > 0 else { return }

        ConfirmationAlertPresenter.present(
            on: viewController,
            title: String(localized: "Remove Duplicates"),
            message: String(localized: "Remove \(duplicateCount) duplicate songs from \"\(playlist.name)\"? The first added copy of each song is kept."),
            confirmTitle: String(localized: "Remove"),
            confirmStyle: .destructive,
        ) { [weak self] in
            self?.playlistStore.removeDuplicateSongs(in: playlist.id)
        }
    }

    private func presentClearSongsAlert(
        playlistProvider: @escaping () -> Playlist?,
        onDidChange: (() -> Void)?,
    ) {
        guard let viewController, let playlist = playlistProvider() else {
            return
        }

        ConfirmationAlertPresenter.present(
            on: viewController,
            title: String(localized: "Clear"),
            message: String(localized: "Remove all songs from \"\(playlist.name)\"? This cannot be undone."),
            confirmTitle: String(localized: "Clear"),
            confirmStyle: .destructive,
        ) { [weak self] in
            self?.playlistStore.clearSongs(in: playlist.id)
            onDidChange?()
        }
    }

    private func makeCopyMenu(for playlist: Playlist) -> UIMenu {
        var children: [UIMenuElement] = [
            CopyMenuProvider.copyAction(
                title: String(localized: "Playlist Name"),
                subtitle: playlist.name,
                symbol: "textformat",
                value: playlist.name,
            ),
        ]

        if !playlist.songs.isEmpty {
            children.append(CopyMenuProvider.copyAction(
                title: String(localized: "All Song Names"),
                subtitle: playlist.songs.first?.title,
                symbol: "music.note.list",
                value: playlist.songs.map(\.title).joined(separator: "\n"),
            ))
        }

        return CopyMenuProvider.menu(children: children)
    }
}
