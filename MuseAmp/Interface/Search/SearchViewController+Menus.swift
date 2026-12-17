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
        if let subject = menuSubject(for: row) {
            return menus.menu(for: subject, playContext: playContext(for: row))
        }
        switch row {
        case .song, .lyrics, .lyricsPassage, .serverSong:
            return nil
        case let .album(hit):
            return albumMenuProvider.menu(
                for: hit.album,
                onOpen: { [weak self] album in self?.openAlbum(album) },
                onDelete: { [weak self] album in self?.confirmDeleteAlbum(album) },
            )
        case let .artist(hit):
            return artistMenuProvider.menu(for: hit.artist) { [weak self] in self?.open(row) }
        case let .playlist(hit):
            return playlistMenu(for: hit.playlistID)
        case .moreLyrics:
            return nil
        case let .serverAlbum(hit):
            return serverAlbumMenu(for: hit)
        case let .serverArtist(hit):
            return UIMenu(children: [
                openAction { [weak self] in self?.open(row) },
                copyArtistNameAction(hit.artist.name, title: String(localized: "Copy Artist Name")),
            ])
        }
    }

    /// What a song, lyric or server song row's menu is about. A lyric row
    /// is a line of its song: Play from Here and Copy Line lead its menu.
    func menuSubject(for row: SearchRow) -> MenuSubject? {
        switch row {
        case let .song(hit):
            .song(SongRef(hit.track))
        case let .lyrics(hit):
            .lyricLine(lyricLine(hit.track, hit.best))
        case let .lyricsPassage(track, passage):
            .lyricLine(lyricLine(track, passage))
        case let .serverSong(hit):
            .song(SongRef(hit.song))
        case .album, .artist, .playlist, .moreLyrics, .serverAlbum, .serverArtist:
            nil
        }
    }

    private func lyricLine(_ track: AudioTrackRecord, _ passage: LyricsPassage) -> LyricLineRef {
        LyricLineRef(song: SongRef(track), time: passage.startTime, text: passage.copyText)
    }

    /// The songs Play plays within, as a tap does: the songs section for a
    /// song, the lyrics section for a lyric row.
    func playContext(for row: SearchRow) -> (@MainActor () -> [SongRef])? {
        switch row {
        case .song:
            { [weak self] in self?.shownSongs(in: .songs) ?? [] }
        case .lyrics, .lyricsPassage:
            { [weak self] in self?.shownSongs(in: .lyrics) ?? [] }
        default:
            nil
        }
    }

    /// Opening from a menu keeps the query, as opening a row does.
    func configureMenus() {
        menus.onOpen = { [weak self] destination in
            guard let self else { return }
            session.commit()
            dismissKeyboard()
            menus.navigator.open(destination)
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
