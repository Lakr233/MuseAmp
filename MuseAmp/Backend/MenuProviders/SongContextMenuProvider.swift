//
//  SongContextMenuProvider.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

final class SongContextMenuProvider {
    struct Configuration {
        var availablePlaylists: (() -> [Playlist])?
        var onAddToPlaylist: ((UUID) -> Void)?
        var showInAlbum: (() -> Void)?
        /// "Go to Artist", below Show in Album (`ArtistMenuProvider`).
        var goToArtist: UIMenuElement?
        var exportItems: (() -> [SongExportItem])?
        var primaryActions: [UIMenuElement] = []
        var libraryActions: [UIMenuElement] = []
        var lyricsActionsBeforeReload: [UIMenuElement] = []
        var secondaryActions: [UIMenuElement] = []
        var destructiveActions: [UIMenuElement] = []
    }

    private let playlistMenuProvider: AddToPlaylistMenuProvider?
    private let exportPresenter: SongExportPresenter?
    private let lyricsReloadService: LyricsReloadService?
    private weak var viewController: UIViewController?

    init(
        playlistMenuProvider: AddToPlaylistMenuProvider? = nil,
        exportPresenter: SongExportPresenter? = nil,
        lyricsReloadService: LyricsReloadService? = nil,
        viewController: UIViewController? = nil,
    ) {
        self.playlistMenuProvider = playlistMenuProvider
        self.exportPresenter = exportPresenter
        self.lyricsReloadService = lyricsReloadService
        self.viewController = viewController
    }

    func menu(
        title: String? = nil,
        for song: PlaylistEntry,
        configuration: Configuration = .init(),
    ) -> UIMenu {
        var libraryActions: [UIMenuElement] = []
        if let playlistMenu = makeAddToPlaylistMenu(for: song, configuration: configuration) {
            libraryActions.append(playlistMenu)
        }
        libraryActions.append(contentsOf: configuration.libraryActions)
        if let showInAlbum = configuration.showInAlbum {
            libraryActions.append(UIAction(
                title: String(localized: "Show in Album"),
                image: UIImage(systemName: "music.note.list"),
            ) { _ in
                showInAlbum()
            })
        }
        if let goToArtist = configuration.goToArtist {
            libraryActions.append(goToArtist)
        }

        var exportActions: [UIMenuElement] = [
            makeExportAction(
                title: String(localized: "Export"),
                symbol: "square.and.arrow.up",
                exportItems: configuration.exportItems,
            ) { presenter, items in
                presenter.present(items: items)
            },
            makeExportAction(
                title: String(localized: "Export Lyrics"),
                symbol: "text.quote",
                exportItems: configuration.exportItems,
            ) { presenter, items in
                presenter.presentLyricsExport(items: items)
            },
        ].compactMap(\.self)
        exportActions.append(contentsOf: configuration.lyricsActionsBeforeReload)
        if let reloadLyricsAction = makeReloadLyricsAction(for: song) {
            exportActions.append(reloadLyricsAction)
        }

        let sections: [UIMenuElement] = [
            configuration.primaryActions,
            libraryActions,
            exportActions,
            [makeCopyMenu(for: song), makeInfoMenu(for: song)],
            configuration.secondaryActions,
            configuration.destructiveActions,
        ].compactMap(MenuSectionProvider.inline)

        return UIMenu(title: title ?? "", children: sections)
    }
}

private extension SongContextMenuProvider {
    func makeAddToPlaylistMenu(
        for song: PlaylistEntry,
        configuration: Configuration,
    ) -> UIMenu? {
        guard let playlistMenuProvider else {
            return nil
        }

        let hasAvailablePlaylists = configuration.availablePlaylists.map { !$0().isEmpty } ?? false
        return playlistMenuProvider.menu(
            songsProvider: { [song] },
            playlistsProvider: hasAvailablePlaylists ? configuration.availablePlaylists : nil,
            allowsCreatingPlaylist: !hasAvailablePlaylists,
            onAdd: configuration.onAddToPlaylist,
        )
    }

    func makeExportAction(
        title: String,
        symbol: String,
        exportItems: (() -> [SongExportItem])?,
        present: @escaping (SongExportPresenter, [SongExportItem]) -> Void,
    ) -> UIAction? {
        guard let exportItems, let exportPresenter else {
            return nil
        }

        return UIAction(title: title, image: UIImage(systemName: symbol)) { _ in
            let items = exportItems()
            guard !items.isEmpty else { return }
            present(exportPresenter, items)
        }
    }

    func makeReloadLyricsAction(for song: PlaylistEntry) -> UIAction? {
        guard let lyricsReloadService, let viewController else { return nil }
        return UIAction(
            title: String(localized: "Reload Lyrics"),
            image: UIImage(systemName: "arrow.clockwise"),
        ) { [weak viewController] _ in
            guard let viewController else { return }
            LyricsReloadPresenter.reloadLyrics(
                for: song.trackID,
                title: song.title,
                using: lyricsReloadService,
                on: viewController,
            )
        }
    }

    func makeInfoMenu(for song: PlaylistEntry) -> UIMenu {
        var children: [UIAction] = []

        if let albumID = song.albumID, !albumID.isEmpty {
            children.append(CopyMenuProvider.copyAction(
                title: String(localized: "Album") + ": \(albumID)",
                symbol: "square.stack",
                value: albumID,
            ))
        }

        children.append(CopyMenuProvider.copyAction(
            title: String(localized: "Song") + ": \(song.trackID)",
            symbol: "music.note",
            value: song.trackID,
        ))

        return UIMenu(
            title: String(localized: "Info"),
            image: UIImage(systemName: "info.circle"),
            children: children,
        )
    }

    func makeCopyMenu(for song: PlaylistEntry) -> UIMenu {
        var children: [UIMenuElement] = [
            CopyMenuProvider.copyAction(
                title: String(localized: "Song Name"),
                subtitle: song.title,
                symbol: "textformat",
                value: song.title,
            ),
            CopyMenuProvider.copyAction(
                title: String(localized: "Artist Name"),
                subtitle: song.artistName,
                symbol: "person.text.rectangle",
                value: song.artistName,
            ),
        ]
        if let albumName = song.albumTitle, !albumName.isEmpty {
            children.append(CopyMenuProvider.copyAction(
                title: String(localized: "Album Name"),
                subtitle: albumName,
                symbol: "square.stack",
                value: albumName,
            ))
        }

        return CopyMenuProvider.menu(children: children)
    }
}
