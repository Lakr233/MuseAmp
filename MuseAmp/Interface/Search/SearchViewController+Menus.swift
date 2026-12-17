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
    func hasContextMenu(for row: SearchRow) -> Bool {
        if case .moreLyrics = row {
            return false
        }
        return true
    }

    func contextMenu(for row: SearchRow) -> UIMenu? {
        switch row {
        case let .song(hit):
            songMenu(for: hit.track, queue: { [weak self] in self?.visibleSongs() ?? [] })
        case let .album(hit):
            albumMenuProvider.menu(
                for: hit.album,
                onOpen: { [weak self] album in self?.openAlbum(album) },
                onDelete: { [weak self] album in self?.confirmDeleteAlbum(album) },
            )
        case let .artist(hit):
            artistMenuProvider.menu(for: hit.artist) { [weak self] in self?.open(row) }
        case let .playlist(hit):
            playlistMenu(for: hit.playlistID)
        case let .lyrics(hit):
            lyricsMenu(for: hit.track, passage: hit.best)
        case let .lyricsPassage(track, passage):
            lyricsMenu(for: track, passage: passage)
        case .moreLyrics:
            nil
        case let .serverSong(hit):
            serverSongMenu(for: hit)
        case let .serverAlbum(hit):
            serverAlbumMenu(for: hit)
        case let .serverArtist(hit):
            UIMenu(children: [
                openAction { [weak self] in self?.open(row) },
                copyArtistNameAction(hit.artist.name, title: String(localized: "Copy Artist Name")),
            ])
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

    // MARK: - Library

    private func songMenu(
        for track: AudioTrackRecord,
        queue: @escaping () -> [PlaybackTrack],
        leading: [UIMenuElement] = [],
    ) -> UIMenu {
        let repairAction = LibraryUI.repairArtworkAction(
            for: track,
            on: self,
            repairService: environment.trackArtworkRepairService,
        )
        let deleteAction = UIAction(
            title: String(localized: "Delete Song"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive,
        ) { [weak self] _ in self?.confirmDeleteSong(track) }

        let menu = menus.songContext.menu(
            title: leading.isEmpty ? track.title.sanitizedTrackTitle : nil,
            for: track.playlistEntry,
            configuration: .init(
                availablePlaylists: { [weak self] in self?.environment.playlistStore.playlists ?? [] },
                showInAlbum: { [weak self] in self?.showInAlbum(track) },
                goToArtist: ArtistMenuProvider.goToArtist(
                    forTrackID: track.trackID,
                    artistName: track.artistName,
                    environment: environment,
                ) { [weak self] artist in self?.goToArtist(artist) },
                exportItems: { [weak self] in self.map { [track.exportItem(paths: $0.environment.paths)] } ?? [] },
                primaryActions: menus.playback.songPrimaryActions(
                    trackProvider: { [weak self] in self.map { track.playbackTrack(paths: $0.environment.paths) } },
                    queueProvider: queue,
                    sourceProvider: { [weak self] in self?.playbackSource ?? .search(query: nil) },
                ),
                secondaryActions: repairAction.map { [$0] } ?? [],
                destructiveActions: [deleteAction],
            ),
        )
        guard let leadingSection = MenuSectionProvider.inline(leading) else { return menu }
        return UIMenu(title: track.title.sanitizedTrackTitle, children: [leadingSection] + menu.children)
    }

    private func lyricsMenu(for track: AudioTrackRecord, passage: LyricsPassage) -> UIMenu {
        songMenu(
            for: track,
            queue: { [weak self] in self?.visibleLyricsSongs() ?? [] },
            leading: [
                UIAction(
                    title: String(localized: "Play from Here"),
                    subtitle: passage.startTime.map(formattedPlaybackTime),
                    image: UIImage(systemName: "play.fill"),
                ) { [weak self] _ in self?.play(track, from: passage) },
                CopyMenuProvider.copyAction(
                    title: String(localized: "Copy Line"),
                    symbol: "doc.on.doc",
                    value: passage.copyText,
                ),
            ],
        )
    }

    func accessibilityActions(track: AudioTrackRecord, passage: LyricsPassage) -> [UIAccessibilityCustomAction] {
        [
            UIAccessibilityCustomAction(name: String(localized: "Play from Here")) { [weak self] _ in
                self?.play(track, from: passage)
                return true
            },
            UIAccessibilityCustomAction(name: String(localized: "Copy Line")) { _ in
                UIPasteboard.general.string = passage.copyText
                return true
            },
            UIAccessibilityCustomAction(name: String(localized: "Show in Album")) { [weak self] _ in
                self?.showInAlbum(track)
                return true
            },
        ]
    }

    private func showInAlbum(_ track: AudioTrackRecord) {
        session.commit()
        dismissKeyboard()
        menus.navigator.open(.album(AlbumReference(track: track)))
    }

    private func goToArtist(_ artist: ArtistReference) {
        session.commit()
        dismissKeyboard()
        openArtist(artist)
    }

    private func playlistMenu(for playlistID: UUID) -> UIMenu {
        playlistMenuProvider.menu(
            playlistProvider: { [weak self] in self?.environment.playlistStore.playlist(for: playlistID) },
            onOpen: { [weak self] playlist in self?.openPlaylist(playlist.id) },
            onShare: { [weak self] playlist in self?.playlistTransferCoordinator.share(playlist: playlist) },
        )
    }

    private func confirmDeleteSong(_ track: AudioTrackRecord) {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Delete Song"),
            message: String(localized: "Delete \"\(track.title)\" from your saved songs? This cannot be undone."),
            confirmTitle: String(localized: "Delete Song"),
            confirmStyle: .destructive,
        ) { [weak self] in
            self?.delete([track])
        }
    }

    private func confirmDeleteAlbum(_ album: AlbumGroup) {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Delete Album"),
            message: album.trackCount == 1
                ? String(localized: "Delete \"\(album.albumTitle)\" and its song? This cannot be undone.")
                : String(localized: "Delete \"\(album.albumTitle)\" and its \(album.trackCount) songs? This cannot be undone."),
            confirmTitle: String(localized: "Delete Album"),
            confirmStyle: .destructive,
        ) { [weak self] in
            guard let self else { return }
            delete(albumMenuProvider.tracks(in: album))
        }
    }

    private func delete(_ tracks: [AudioTrackRecord]) {
        guard !tracks.isEmpty else { return }
        environment.libraryDatabase.removeTracks(tracks)
        environment.playbackController.removeTracksFromQueue(trackIDs: Set(tracks.map(\.trackID)))
    }

    // MARK: - Server

    private func serverSongMenu(for hit: ServerSongHit) -> UIMenu {
        let song = hit.song
        let albumID = song.relationships?.albums?.data.first?.id ?? "unknown"
        let sections: [[UIMenuElement]] = [
            [downloadAction { [weak self] in
                guard let self else { return }
                submitDownload([song], albumID: albumID)
            }],
            [
                menus.playlist.menu(songsProvider: { [song.playlistEntry()] }),
                UIAction(
                    title: String(localized: "Show in Album"),
                    image: UIImage(systemName: "music.note.list"),
                ) { [weak self] _ in self?.open(.serverSong(hit)) },
                ArtistMenuProvider.goToArtist(
                    forTrackID: song.id,
                    artistName: song.attributes.artistName,
                    environment: environment,
                ) { [weak self] artist in self?.goToArtist(artist) },
            ],
            [CopyMenuProvider.menu(children: [
                CopyMenuProvider.copyAction(
                    title: String(localized: "Song Name"),
                    subtitle: song.attributes.name,
                    symbol: "textformat",
                    value: song.attributes.name,
                ),
                copyArtistNameAction(song.attributes.artistName),
            ])],
        ]
        return UIMenu(
            title: hit.title.text,
            children: sections.compactMap(MenuSectionProvider.inline),
        )
    }

    private func serverAlbumMenu(for hit: ServerAlbumHit) -> UIMenu {
        let album = hit.album
        let sections: [[UIMenuElement]] = [
            [
                openAction { [weak self] in self?.open(.serverAlbum(hit)) },
                ArtistMenuProvider.goToArtist(
                    forAlbumID: album.id,
                    artistName: album.attributes.artistName,
                    environment: environment,
                ) { [weak self] artist in self?.goToArtist(artist) },
                downloadAction { [weak self] in self?.downloadAlbum(album) },
            ],
            [CopyMenuProvider.menu(children: [
                CopyMenuProvider.copyAction(
                    title: String(localized: "Album Name"),
                    subtitle: album.attributes.name,
                    symbol: "square.stack",
                    value: album.attributes.name,
                ),
                copyArtistNameAction(album.attributes.artistName),
            ])],
        ]
        return UIMenu(title: album.attributes.name, children: sections.compactMap(MenuSectionProvider.inline))
    }

    private func downloadAlbum(_ album: CatalogAlbum) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let detail = try await environment.apiClient.album(id: album.id)
                submitDownload(detail?.relationships?.tracks?.data ?? [], albumID: album.id)
            } catch {
                // The transport error names the host and the request; the
                // wording of the album page says what to do instead.
                AppLog.error(self, "downloadAlbum failed albumID=\(album.id) error=\(error)")
                ConfirmationAlertPresenter.presentNotice(
                    on: self,
                    title: String(localized: "Can't Reach Server"),
                    message: String(localized: "Make sure your server is running and available on this network."),
                )
            }
        }
    }

    private func submitDownload(_ songs: [CatalogSong], albumID: String) {
        let requests = songs.map { $0.downloadRequest(albumID: albumID, apiClient: environment.apiClient) }
        DownloadSubmissionFeedbackPresenter.present(environment.downloadManager.submitRequests(requests))
    }

    private func downloadAction(_ perform: @escaping () -> Void) -> UIAction {
        UIAction(
            title: String(localized: "Download"),
            image: UIImage(systemName: "arrow.down.circle"),
            attributes: environment.serverAvailability.availability == .offline ? .disabled : [],
        ) { _ in perform() }
    }

    private func openAction(_ perform: @escaping () -> Void) -> UIAction {
        UIAction(title: String(localized: "Open"), image: UIImage(systemName: "arrow.right.circle")) { _ in perform() }
    }

    private func copyArtistNameAction(_ name: String, title: String = String(localized: "Artist Name")) -> UIAction {
        CopyMenuProvider.copyAction(
            title: title,
            subtitle: name,
            symbol: "person.text.rectangle",
            value: name,
        )
    }
}
