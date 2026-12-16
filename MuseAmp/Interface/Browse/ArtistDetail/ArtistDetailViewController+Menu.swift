//
//  ArtistDetailViewController+Menu.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

extension ArtistDetailViewController {
    /// The (...) menu: Play Next, Add to Queue, Add to Playlist, Copy Artist Name
    /// (UI 4). No "download everything": one tap could queue hundreds of
    /// files.
    func buildNavigationMenu() -> UIMenu {
        var sections: [UIMenuElement] = []
        if !playbackRows.isEmpty {
            let tracks = playbackTracks()
            sections.append(UIMenu(options: .displayInline, children: [
                menus.playback.makePlayNextAction(tracks: tracks),
                menus.playback.makeAddToQueueAction(tracks: tracks),
            ]))
            if !environment.playlistStore.playlists.isEmpty {
                sections.append(UIMenu(options: .displayInline, children: [
                    menus.playlist.menu(songsProvider: { [weak self] in
                        self?.playbackRows.map(\.playlistEntry) ?? []
                    }),
                ]))
            }
        }
        sections.append(UIMenu(options: .displayInline, children: [
            CopyMenuProvider.copyAction(
                title: String(localized: "Copy Artist Name"),
                symbol: "square.on.square",
                value: artist.displayName,
            ),
        ]))
        return UIMenu(children: sections)
    }

    func playbackTracks() -> [PlaybackTrack] {
        let paths = environment.paths
        return playbackRows.map { $0.playbackTrack(paths: paths) }
    }

    /// Downloaded songs, newest album first, in track order (UI 4). Read
    /// again at the tap, so it never plays a list from before an import.
    func playArtist(shuffle: Bool) {
        let key = reference.key
        let databaseManager = environment.databaseManager
        let paths = environment.paths
        let source = playbackSource
        Task { @MainActor [weak self] in
            let rows: [LibrarySongRow]
            do {
                rows = try await databaseManager.read { try $0.artistPlaybackQueue(key: key) }
            } catch {
                AppLog.error("ArtistDetailViewController", "playArtist read failed error=\(error)")
                rows = self?.playbackRows ?? []
            }
            guard let self else { return }
            let tracks = rows.map { $0.playbackTrack(paths: paths) }
            let title = shuffle ? String(localized: "Shuffle Play") : String(localized: "Play")
            guard !tracks.isEmpty else {
                PlaybackFeedbackPresenter.presentFailure(title: title)
                return
            }
            let didPlay = await environment.playbackController.play(tracks: tracks, source: source, shuffle: shuffle)
            if didPlay {
                PlaybackFeedbackPresenter.presentPlaySuccess(tracks: tracks, shuffle: shuffle)
            } else {
                PlaybackFeedbackPresenter.presentFailure(title: title)
            }
        }
    }

    // MARK: - Albums

    func albumMenu(for album: ResolvedArtistAlbum, in section: ArtistSection) -> UIMenu {
        var open: [UIMenuElement] = [
            UIAction(title: String(localized: "Open Album"), image: UIImage(systemName: "chevron.forward")) { [weak self] _ in
                self?.openAlbum(album)
            },
        ]
        if section == .appearsOn, !album.isCompilation {
            open.append(ArtistMenuProvider.goToArtist(
                forAlbumID: album.id,
                artistName: album.artistName,
                excluding: reference.key,
                environment: environment,
                open: { [weak self] artist in self?.menus.navigator.open(.artist(artist)) },
            ))
        }
        let copy = CopyMenuProvider.copyAction(
            title: String(localized: "Copy Album Name"),
            subtitle: album.displayTitle,
            symbol: "square.on.square",
            value: album.displayTitle,
        )
        return UIMenu(title: album.displayTitle, children: [
            UIMenu(options: .displayInline, children: open),
            UIMenu(options: .displayInline, children: [copy]),
        ])
    }

    // MARK: - Songs

    func songMenu(for song: LibrarySongRow) -> UIMenu? {
        let paths = environment.paths
        let entry = song.playlistEntry
        let shown = artist.songs
        return menus.songContext.menu(
            title: song.title,
            for: entry,
            configuration: .init(
                availablePlaylists: { [weak self] in self?.environment.playlistStore.playlists ?? [] },
                showInAlbum: { [weak self] in
                    self?.menus.navigator.open(.album(AlbumReference(songRow: song)))
                },
                goToArtist: ArtistMenuProvider.goToArtist(
                    forTrackID: song.trackID,
                    artistName: song.artistName,
                    excluding: reference.key,
                    environment: environment,
                    open: { [weak self] artist in self?.menus.navigator.open(.artist(artist)) },
                ),
                exportItems: { [song.exportItem(paths: paths)] },
                primaryActions: menus.playback.songPrimaryActions(
                    trackProvider: { song.playbackTrack(paths: paths) },
                    queueProvider: { shown.map { $0.playbackTrack(paths: paths) } },
                    sourceProvider: { [weak self] in self?.playbackSource ?? .library },
                ),
            ),
        )
    }
}
