//
//  AlbumDetailViewController+Menu.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

// MARK: - Menu Building

extension AlbumDetailViewController {
    func buildAddMenu() -> UIMenu {
        let downloadAll = makeDownloadAllAction()

        let copyMenu = CopyMenuProvider.albumMenu(
            albumName: album.attributes.name,
            artistName: album.attributes.artistName,
            songNames: tracks.map(\.attributes.name),
        )

        var menuSections: [UIMenuElement] = []
        if let playbackSection = MenuSectionProvider.inline(albumPrimaryPlaybackActions()) {
            menuSections.append(playbackSection)
        }
        menuSections.append(UIMenu(options: .displayInline, children: [downloadAll]))
        let exportActions = makeAlbumExportActions()
        if !exportActions.isEmpty {
            menuSections.append(UIMenu(options: .displayInline, children: exportActions))
        }
        menuSections.append(UIMenu(options: .displayInline, children: [
            makeAddToPlaylistMenu(),
            makeSaveAsPlaylistAction(),
        ]))
        let resolved = model.state.album
        let goToArtist = ArtistMenuProvider.goToArtist(resolved.isCompilation ? [] : resolved.artists) { [weak self] in
            self?.menus.navigator.open(.artist($0))
        }
        menuSections.append(UIMenu(options: .displayInline, children: [goToArtist, copyMenu].compactMap(\.self)))
        return UIMenu(children: menuSections)
    }

    func albumPrimaryPlaybackActions() -> [UIMenuElement] {
        guard !tracks.isEmpty else { return [] }
        let shufflePlayAction = UIAction(
            title: String(localized: "Shuffle Play"),
            image: UIImage(systemName: "shuffle"),
        ) { [weak self] _ in
            self?.playAlbum(shuffle: true)
        }
        let playNextAction = UIAction(
            title: String(localized: "Play Next"),
            image: UIImage(systemName: "text.insert"),
        ) { [weak self] _ in
            self?.queueDownloadedAlbumTracks(playNext: true)
        }
        let addToQueueAction = UIAction(
            title: String(localized: "Add to Queue"),
            image: UIImage(systemName: "text.append"),
        ) { [weak self] _ in
            self?.queueDownloadedAlbumTracks(playNext: false)
        }

        return [
            UIAction(
                title: String(localized: "Play"),
                image: UIImage(systemName: "play.fill"),
            ) { [weak self] _ in
                self?.playAlbum()
            },
            PlaybackMenuProvider.makePlayAtMenu(children: [shufflePlayAction, playNextAction, addToQueueAction]),
        ]
    }
}

// MARK: - Menu Support

extension AlbumDetailViewController {
    func makeAlbumExportActions() -> [UIMenuElement] {
        let downloadedItems = tracks.compactMap { exportItem(for: $0) }
        guard !downloadedItems.isEmpty else { return [] }

        let exportAction = UIAction(
            title: String(localized: "Export"),
            image: UIImage(systemName: "square.and.arrow.up"),
        ) { [weak self] _ in
            guard let self else { return }
            let items = tracks.compactMap { self.exportItem(for: $0) }
            menus.export.present(
                items: items,
                barButtonItem: navigationItem.rightBarButtonItem,
            )
        }

        let exportLyricsAction = UIAction(
            title: String(localized: "Export Lyrics"),
            image: UIImage(systemName: "text.quote"),
        ) { [weak self] _ in
            guard let self else { return }
            let items = tracks.compactMap { self.exportItem(for: $0) }
            menus.export.presentLyricsExport(
                items: items,
                barButtonItem: navigationItem.rightBarButtonItem,
            )
        }

        return [exportAction, exportLyricsAction]
    }

    func makeDownloadAllAction() -> UIAction {
        DownloadMenuProvider.downloadAllAction(
            allDownloaded: areAllTracksDownloaded,
        ) { [weak self] in
            self?.saveToLibrary()
        }
    }

    func makeSaveAsPlaylistAction() -> UIAction {
        if tracks.isEmpty {
            return UIAction(
                title: String(localized: "Save as Playlist"),
                image: UIImage(systemName: "plus.rectangle.on.folder"),
                attributes: .disabled,
            ) { _ in }
        }
        return UIAction(
            title: String(localized: "Save as Playlist"),
            image: UIImage(systemName: "plus.rectangle.on.folder"),
        ) { [weak self] _ in
            self?.saveAlbumAsPlaylist()
        }
    }

    /// Add to Playlist > every playlist, then New Playlist… named after the
    /// album (decision 2), from the menu host; it replaces Save to
    /// Playlist. The playlists are read when the menu opens.
    func makeAddToPlaylistMenu() -> UIMenuElement {
        let albumID = album.id
        let albumName = album.attributes.name
        return menus.deferredItem(
            .addToPlaylist,
            for: .album(AlbumRef(album)),
            knownSongs: { [weak self] in
                self?.tracks.map { SongRef($0, albumID: albumID, albumName: $0.attributes.albumName ?? albumName) }
            },
        )
    }
}
