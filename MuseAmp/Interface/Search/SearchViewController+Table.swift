//
//  SearchViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import SubsonicClientKit
import UIKit

// MARK: - Cells

extension SearchViewController {
    func cell(in tableView: UITableView, at indexPath: IndexPath, for item: SearchTableItem) -> UITableViewCell? {
        guard case let .row(id) = item else {
            let cell = tableView.dequeueReusableCell(withIdentifier: SearchStatusCell.reuseID, for: indexPath)
            if let cell = cell as? SearchStatusCell {
                cell.configure(activity: presented.activity)
                cell.onRetry = { [weak self] in self?.session.retryServer() }
            }
            return cell
        }
        guard let row = rowsByID[id] else { return nil }
        let cell = tableView.dequeueReusableCell(withIdentifier: row.cellReuseID, for: indexPath)
        configure(cell, with: row)
        if let subject = menuSubject(for: row) {
            menus.applyAccessibilityActions(to: cell, for: subject, playContext: playContext(for: row))
        }
        if case let .results(kind) = resultsDataSource.sectionIdentifier(for: indexPath.section) {
            cell.accessibilityIdentifier = "search.result.\(kind.rawValue).\(indexPath.row)"
        }
        return cell
    }

    private func configure(_ cell: UITableViewCell, with row: SearchRow) {
        switch (row, cell) {
        case let (.song(hit), cell as SearchSongCell):
            cell.configure(
                content: SongRowContent(
                    audioTrack: hit.track,
                    artworkURL: environment.paths.cachedArtworkURL(for: hit.track.trackID),
                ),
                title: hit.title,
                subtitle: .joinedForDisplay([hit.artist, hit.album]),
            )

        case let (.album(hit), cell as SearchMediaCell):
            cell.configure(
                content: MediaRowContent(title: hit.title.text, placeholderIcon: "square.stack.fill"),
                title: hit.title,
                subtitle: .joinedForDisplay([hit.artist, Self.songCount(hit.album.trackCount)]),
                artworkURL: environment.paths.cachedArtworkURL(for: hit.album.artworkTrackID ?? hit.album.albumID),
            )

        case let (.artist(hit), cell as SearchMediaCell):
            // Counted and drawn as in the Artists list.
            let row = ArtistRowContent(
                reference: hit.artist,
                title: hit.name.text,
                albumCount: hit.albumCount,
                songCount: hit.songCount,
                artwork: nil,
            )
            cell.configure(
                content: Self.artistContent(title: hit.name.text),
                title: hit.name,
                subtitle: HighlightedText(text: row.subtitle),
                artworkURL: hit.artworkTrackID.flatMap(environment.paths.cachedArtworkURL(for:)),
            )

        case let (.playlist(hit), cell as PlaylistCell):
            guard let playlist = environment.playlistStore.playlist(for: hit.playlistID) else { return }
            cell.configure(
                with: playlist,
                subtitle: nil,
                apiClient: environment.apiClient,
                artworkCache: environment.playlistCoverArtworkCache,
                paths: environment.paths,
            )
            cell.applyHighlights(
                title: hit.name,
                subtitle: .joinedForDisplay([Self.songCount(hit.trackCount)] + (hit.matchedSong.map { [$0] } ?? [])),
            )

        case let (.lyrics(hit), cell as SearchLyricsCell):
            cell.configure(
                hit: hit,
                artworkURL: environment.paths.cachedArtworkURL(for: hit.track.trackID),
                lineWidth: lyricsLineWidth,
            )

        case let (.lyricsPassage(_, passage), cell as SearchLyricsPassageCell):
            cell.configure(passage: passage, lineWidth: lyricsLineWidth)

        case let (.moreLyrics(_, count), cell as SearchMoreLyricsCell):
            cell.configure(count: count)

        case let (.serverSong(hit), cell as SearchSongCell):
            let attributes = hit.song.attributes
            cell.configure(
                content: SongRowContent(
                    title: hit.title.text,
                    trailingText: attributes.durationInMillis.map { formattedDuration(millis: $0) },
                    artworkURL: serverArtworkURL(attributes.artwork),
                ),
                title: hit.title,
                subtitle: .joinedForDisplay([hit.artist, hit.album]),
            )
            markAsNotDownloaded(cell)

        case let (.serverAlbum(hit), cell as SearchMediaCell):
            let attributes = hit.album.attributes
            cell.configure(
                content: MediaRowContent(title: hit.title.text, placeholderIcon: "square.stack.fill"),
                title: hit.title,
                subtitle: .joinedForDisplay([hit.artist] + (attributes.trackCount.map { [Self.songCount($0)] } ?? [])),
                artworkURL: serverArtworkURL(attributes.artwork),
            )
            markAsNotDownloaded(cell)

        case let (.serverArtist(hit), cell as SearchMediaCell):
            let row = ArtistRowContent(
                reference: hit.artist,
                title: hit.name.text,
                albumCount: hit.albumCount ?? 0,
                songCount: 0,
                artwork: nil,
            )
            cell.configure(
                content: Self.artistContent(title: hit.name.text),
                title: hit.name,
                subtitle: HighlightedText(text: row.subtitle),
                artworkURL: serverArtworkURL(hit.artwork),
            )

        default:
            break
        }
    }

    /// Rows read from stored metadata carry only a cover art ID; it is
    /// signed here, at the size the row shows.
    private func serverArtworkURL(_ artwork: Artwork?) -> URL? {
        ArtworkReference(artwork: artwork)?.displayURL(paths: environment.paths, apiClient: environment.apiClient, size: 88)
    }

    /// A round image with the Artists list's placeholder.
    private static func artistContent(title: String) -> MediaRowContent {
        MediaRowContent(
            title: title,
            placeholderIcon: ArtistMenuProvider.symbol,
            cornerRadius: AmMediaCell.artistArtworkSide / 2,
        )
    }

    private static func songCount(_ count: Int) -> HighlightedText {
        HighlightedText(text: count == 1 ? String(localized: "1 song") : String(localized: "\(count) songs"))
    }

    /// The text column of a song row without a duration.
    private var lyricsLineWidth: CGFloat {
        let safeArea = resultsTableView.safeAreaInsets
        return resultsTableView.bounds.width - safeArea.left - safeArea.right
            - SearchLyricsLayout.textInset - InterfaceStyle.Spacing.small
    }

    /// The section header says so on screen; a row read out on its own has to
    /// say it itself.
    private func markAsNotDownloaded(_ cell: UITableViewCell) {
        cell.accessibilityLabel = [cell.accessibilityLabel ?? "", String(localized: "Not downloaded")].joinedForDisplay
    }
}

private extension SearchRow {
    var cellReuseID: String {
        switch self {
        case .song, .serverSong: SearchSongCell.reuseID
        case .album, .artist, .serverAlbum, .serverArtist: SearchMediaCell.reuseID
        case .playlist: PlaylistCell.reuseID
        case .lyrics: SearchLyricsCell.reuseID
        case .lyricsPassage: SearchLyricsPassageCell.reuseID
        case .moreLyrics: SearchMoreLyricsCell.reuseID
        }
    }
}

extension SearchRow {
    /// The local track whose cover the row shows.
    var artworkTrackID: String? {
        switch self {
        case let .song(hit): hit.track.trackID
        case let .album(hit): hit.album.artworkTrackID
        case let .artist(hit): hit.artworkTrackID
        case let .lyrics(hit): hit.track.trackID
        case .playlist, .lyricsPassage, .moreLyrics, .serverSong, .serverAlbum, .serverArtist: nil
        }
    }
}

// MARK: - Headers

extension SearchViewController {
    func refreshVisibleHeaders() {
        for section in resultsDataSource.snapshot().sectionIdentifiers.indices {
            guard let header = resultsTableView.headerView(forSection: section) as? SearchSectionHeaderView
            else { continue }
            configureResultsHeader(header, section: section)
        }
    }

    /// In a scope the selected capsule already names the rows, so only the
    /// server's part keeps its header.
    private func headerKind(forSection section: Int) -> SearchSectionKind? {
        guard case let .results(kind) = resultsDataSource.sectionIdentifier(for: section),
              presented.scope == .all || kind.isServer
        else { return nil }
        return kind
    }

    private func configureResultsHeader(_ header: SearchSectionHeaderView, section: Int) {
        guard let kind = headerKind(forSection: section) else { return }
        let canShowAll = presented.scope == .all
            && presented.sections.first { $0.kind == kind }?.canShowAll ?? false
        header.configure(
            title: kind.title,
            accessoryTitle: canShowAll ? String(localized: "Show All") : nil,
        ) { [weak self] in
            self?.selectScope(kind.scope)
        }
    }
}

// MARK: - Delegate

extension SearchViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        // Asked first: a header that is dequeued and not returned stays on
        // screen, behind the rows.
        guard tableView === historyTableView || headerKind(forSection: section) != nil else { return nil }
        guard let header = tableView.dequeueReusableHeaderFooterView(
            withIdentifier: SearchSectionHeaderView.reuseID,
        ) as? SearchSectionHeaderView else { return nil }
        if tableView === historyTableView {
            header.configure(title: String(localized: "Recent"), accessoryTitle: String(localized: "Clear")) { [weak self] in
                self?.session.clearHistory()
            }
            return header
        }
        configureResultsHeader(header, section: section)
        return header
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        if tableView === historyTableView || headerKind(forSection: section) != nil {
            return UITableView.automaticDimension
        }
        // The scope row above the first section already leaves some room.
        return section == 0 ? 4 : InterfaceStyle.Spacing.xSmall
    }

    func tableView(_ tableView: UITableView, estimatedHeightForHeaderInSection section: Int) -> CGFloat {
        tableView === historyTableView || headerKind(forSection: section) != nil ? 46 : 8
    }

    func tableView(_: UITableView, heightForFooterInSection _: Int) -> CGFloat {
        .leastNormalMagnitude
    }

    func tableView(_: UITableView, viewForFooterInSection _: Int) -> UIView? {
        nil
    }

    func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        tableView === historyTableView || resultsDataSource.itemIdentifier(for: indexPath) != .status
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if tableView === historyTableView {
            guard let query = historyDataSource.itemIdentifier(for: indexPath) else { return }
            runHistoryEntry(query)
            return
        }
        guard case let .row(id) = resultsDataSource.itemIdentifier(for: indexPath), let row = rowsByID[id]
        else { return }
        open(row)
    }

    func tableView(_ tableView: UITableView, willDisplay _: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard tableView === resultsTableView,
              case let .row(id) = resultsDataSource.itemIdentifier(for: indexPath)
        else { return }
        session.loadMoreIfNeeded(after: id)
    }

    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard tableView === historyTableView, let query = historyDataSource.itemIdentifier(for: indexPath)
        else { return nil }
        let delete = UIContextualAction(
            style: .destructive,
            title: String(localized: "Delete"),
        ) { [weak self] _, _, completion in
            self?.session.removeHistory(query)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        let identifier = indexPath as NSIndexPath
        if tableView === historyTableView {
            guard let query = historyDataSource.itemIdentifier(for: indexPath) else { return nil }
            return UIContextMenuConfiguration(identifier: identifier, previewProvider: nil) { [weak self] _ in
                self?.historyMenu(for: query)
            }
        }
        guard case let .row(id) = resultsDataSource.itemIdentifier(for: indexPath), let row = rowsByID[id],
              hasContextMenu(for: row)
        else { return nil }
        // Songs, lyric rows and server songs: the host's menu, named by
        // the row. Albums, artists and playlists keep theirs (phase 3).
        if let subject = menuSubject(for: row) {
            return menus.contextMenu(subject, rowKey: id.menuKey, playContext: playContext(for: row))
        }
        return UIContextMenuConfiguration(identifier: identifier, previewProvider: nil) { [weak self] _ in
            self?.contextMenu(for: row)
        }
    }

    func tableView(
        _ tableView: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        menuPreview(for: configuration, in: tableView)
    }

    func tableView(
        _ tableView: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        menuPreview(for: configuration, in: tableView)
    }

    func tableView(
        _ tableView: UITableView,
        willDisplayContextMenu configuration: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        guard tableView === resultsTableView else { return }
        menus.contextMenuWillDisplay(configuration)
    }

    func tableView(
        _ tableView: UITableView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?,
    ) {
        guard tableView === resultsTableView else { return }
        menus.contextMenuWillEnd(animator: animator)
    }

    /// A song menu names its row, which may have moved since it opened.
    private func menuPreview(for configuration: UIContextMenuConfiguration, in tableView: UITableView) -> UITargetedPreview? {
        MenuPreview.targetedPreview(for: configuration, in: tableView) { [weak self] itemID in
            guard let self, tableView === resultsTableView, let key = itemID.rowKey,
                  let row = presented.sections.lazy.flatMap(\.rows).first(where: { $0.id.menuKey == key })
            else { return nil }
            return resultsDataSource.indexPath(for: .row(row.id))
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === resultsTableView, !decelerate else { return }
        recordScrollAnchor()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === resultsTableView else { return }
        recordScrollAnchor()
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        guard scrollView === resultsTableView else { return }
        recordScrollAnchor()
    }
}

// MARK: - Opening rows

extension SearchViewController {
    func open(_ row: SearchRow) {
        if case let .moreLyrics(trackID, _) = row {
            session.expandLyrics(trackID: trackID)
            return
        }
        session.commit()
        dismissKeyboard()
        switch row {
        case let .song(hit):
            play(hit.track)
        case let .album(hit):
            openAlbum(hit.album)
        case let .artist(hit):
            openArtist(hit.artist)
        case let .playlist(hit):
            openPlaylist(hit.playlistID)
        case let .lyrics(hit):
            playTapped(hit.track, from: hit.best)
        case let .lyricsPassage(track, passage):
            playTapped(track, from: passage)
        case .moreLyrics:
            break
        case let .serverSong(hit):
            menus.navigator.open(.album(AlbumReference(song: hit.song)))
        case let .serverAlbum(hit):
            menus.navigator.open(.album(AlbumReference(album: hit.album)))
        case let .serverArtist(hit):
            openArtist(hit.artist)
        }
    }

    func openAlbum(_ album: AlbumGroup) {
        menus.navigator.open(.album(AlbumReference(album: album)))
    }

    func openPlaylist(_ playlistID: UUID) {
        navigationController?.pushViewController(
            PlaylistDetailViewController(playlistID: playlistID, environment: environment),
            animated: true,
        )
    }

    /// A server artist carries its ID; a library artist opens from the
    /// library, offline too.
    func openArtist(_ artist: ArtistReference) {
        menus.navigator.open(.artist(artist))
    }

    private func play(_ track: AudioTrackRecord) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await environment.playbackController.performPrimaryAction(
                on: track.playbackTrack(paths: environment.paths),
                in: { self.visibleSongs() },
                source: playbackSource,
            )
        }
    }

    /// A tap on a lyrics row: a song other than the current one starts at
    /// the line. Play from Here in the row's menu always does.
    private func playTapped(_ track: AudioTrackRecord, from passage: LyricsPassage) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await environment.playbackController.performPrimaryAction(
                on: track.playbackTrack(paths: environment.paths),
                in: { self.visibleLyricsSongs() },
                source: playbackSource,
                start: .lyricLine(passage.startTime ?? 0),
            )
        }
    }

    /// The user picked a moment, so the song starts there now. What is in the
    /// queue stays, with this song added after the current one.
    func play(_ track: AudioTrackRecord, from passage: LyricsPassage) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let didStart = await environment.playbackController.play(
                track.playbackTrack(paths: environment.paths),
                at: passage.startTime ?? 0,
                queueIfIdle: visibleLyricsSongs(),
                source: playbackSource,
            )
            if !didStart {
                PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play from Here"))
            }
        }
    }

    var playbackSource: PlaybackSource {
        .search(query: presented.query?.text)
    }

    /// The songs of one section, for the menus' Play.
    func shownSongs(in kind: SearchSectionKind) -> [SongRef] {
        presented.sections
            .filter { $0.kind == kind }
            .flatMap(\.rows)
            .compactMap { row in
                switch row {
                case let .song(hit): SongRef(hit.track)
                case let .lyrics(hit): SongRef(hit.track)
                default: nil
                }
            }
    }

    func visibleSongs() -> [PlaybackTrack] {
        playbackTracks(in: .songs) { row in
            guard case let .song(hit) = row else { return nil }
            return hit.track
        }
    }

    func visibleLyricsSongs() -> [PlaybackTrack] {
        playbackTracks(in: .lyrics) { row in
            guard case let .lyrics(hit) = row else { return nil }
            return hit.track
        }
    }

    private func playbackTracks(
        in kind: SearchSectionKind,
        track: (SearchRow) -> AudioTrackRecord?,
    ) -> [PlaybackTrack] {
        presented.sections
            .filter { $0.kind == kind }
            .flatMap(\.rows)
            .compactMap(track)
            .map { $0.playbackTrack(paths: environment.paths) }
    }
}

extension SearchRowID {
    /// The row's key in a menu's identifier.
    var menuKey: String {
        switch self {
        case let .song(id): "song:\(id)"
        case let .album(id): "album:\(id)"
        case let .artist(key): "artist:\(key)"
        case let .playlist(id): "playlist:\(id.uuidString)"
        case let .lyrics(id): "lyrics:\(id)"
        case let .lyricsPassage(id, index): "lyricsPassage:\(index):\(id)"
        case let .moreLyrics(id): "moreLyrics:\(id)"
        case let .serverSong(id): "serverSong:\(id)"
        case let .serverAlbum(id): "serverAlbum:\(id)"
        case let .serverArtist(id): "serverArtist:\(id)"
        }
    }
}
