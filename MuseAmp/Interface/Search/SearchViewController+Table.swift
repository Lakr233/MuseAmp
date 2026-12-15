//
//  SearchViewController+Table.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import SnapKit
import SubsonicClientKit
import UIKit

extension SearchViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        if tableView === historyTableView {
            guard !searchHistory.isEmpty else { return nil }
            let headerView = tableView.dequeueReusableHeaderFooterView(
                withIdentifier: SearchSectionHeaderView.reuseID,
            ) as! SearchSectionHeaderView
            headerView.configure(title: String(localized: "Recent"), accessoryTitle: String(localized: "Clear"))
            headerView.setAccessoryAction(UIAction { [weak self] _ in self?.clearHistory() })
            return headerView
        }

        let sections = diffableDataSource.snapshot().sectionIdentifiers
        guard sections.indices.contains(section) else { return nil }
        let headerView = tableView.dequeueReusableHeaderFooterView(
            withIdentifier: SearchSectionHeaderView.reuseID,
        ) as! SearchSectionHeaderView
        headerView.configure(title: sections[section].title)
        return headerView
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        if tableView === historyTableView {
            guard let query = historyDataSource.itemIdentifier(for: indexPath) else { return }
            searchController.searchBar.text = query
            searchController.isActive = true
            performSearch(query: query)
            updateHistoryVisibility()
            return
        }

        guard let item = diffableDataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case let .showMore(section):
            loadMore(section: section)
        case let .album(id):
            guard let album = searchState.albums.items.first(where: { $0.id == id }) else { return }
            menus.albumNavigation.pushAlbumDetail(album: album)
        case let .song(id):
            guard let song = searchState.songs.items.first(where: { $0.id == id }) else { return }
            menus.albumNavigation.pushAlbumDetail(forCatalogSong: song)
        case let .lyricsMatch(id):
            guard let match = searchState.lyricsMatches.first(where: { $0.track.trackID == id }) else { return }
            playLyricsMatch(match)
        }
    }

    func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard tableView === self.tableView,
              let item = diffableDataSource.itemIdentifier(for: indexPath)
        else { return nil }

        switch item {
        case let .song(id):
            guard let song = searchState.songs.items.first(where: { $0.id == id }) else { return nil }
            return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
                self?.buildSongMenu(for: song)
            }
        case let .lyricsMatch(id):
            guard let match = searchState.lyricsMatches.first(where: { $0.track.trackID == id }) else { return nil }
            return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
                self?.buildLyricsMatchMenu(for: match.track)
            }
        case .album, .showMore:
            return nil
        }
    }

    func tableView(
        _ tableView: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        guard tableView === self.tableView else { return nil }
        return CellContextMenuPreviewHelper.targetedPreview(for: configuration, in: tableView)
    }

    func tableView(
        _ tableView: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        guard tableView === self.tableView else { return nil }
        return CellContextMenuPreviewHelper.targetedPreview(for: configuration, in: tableView)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard tableView === historyTableView,
              let query = historyDataSource.itemIdentifier(for: indexPath)
        else { return nil }

        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { [weak self] _, _, completion in
            guard let self else { return completion(false) }
            searchHistory.removeAll { $0 == query }
            historyStore.save(searchHistory)
            applyHistorySnapshot(animating: true)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}

extension SearchViewController {
    func buildSongMenu(for song: CatalogSong) -> UIMenu {
        buildTrackMenu(
            for: song.playlistEntry(),
            showInAlbum: { [weak self] in self?.menus.albumNavigation.pushAlbumDetail(forCatalogSong: song) },
            trackProvider: { [weak self] in self.map { song.playbackTrack(apiClient: $0.apiClient) } },
            queueProvider: { [weak self] in
                guard let self else { return [] }
                return searchState.songs.items.map { $0.playbackTrack(apiClient: apiClient) }
            },
            repairAction: LibraryUI.repairArtworkAction(forTrackID: song.id, on: self, environment: environment),
        )
    }

    func buildLyricsMatchMenu(for track: AudioTrackRecord) -> UIMenu {
        buildTrackMenu(
            for: track.playlistEntry,
            showInAlbum: { [weak self] in
                self?.menus.albumNavigation.pushAlbumDetail(
                    songID: track.trackID,
                    albumID: track.albumID,
                    albumName: track.albumTitle,
                    artistName: track.artistName,
                )
            },
            trackProvider: { [weak self] in self.map { track.playbackTrack(paths: $0.environment.paths) } },
            queueProvider: { [weak self] in self?.lyricsMatchPlaybackTracks() ?? [] },
        )
    }

    private func buildTrackMenu(
        for entry: PlaylistEntry,
        showInAlbum: @escaping () -> Void,
        trackProvider: @escaping () -> PlaybackTrack?,
        queueProvider: @escaping () -> [PlaybackTrack],
        repairAction: UIAction? = nil,
    ) -> UIMenu {
        menus.songContext.menu(
            for: entry,
            configuration: .init(
                availablePlaylists: { [weak self] in self?.environment.playlistStore.playlists ?? [] },
                showInAlbum: showInAlbum,
                primaryActions: menus.playback.songPrimaryActions(
                    trackProvider: trackProvider,
                    queueProvider: queueProvider,
                    sourceProvider: { [weak self] in .search(query: self?.searchState.currentQuery.nilIfEmpty) },
                ),
                secondaryActions: repairAction.map { [$0] } ?? [],
            ),
        )
    }

    func playLyricsMatch(_ match: LyricsSearchService.Match) {
        let allTracks = lyricsMatchPlaybackTracks()
        let track = match.track.playbackTrack(paths: environment.paths)
        let startIndex = allTracks.firstIndex(of: track) ?? 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            await environment.playbackController.play(
                tracks: allTracks.isEmpty ? [track] : allTracks,
                startAt: startIndex,
                source: .search(query: searchState.currentQuery.nilIfEmpty),
            )
        }
    }

    func lyricsMatchPlaybackTracks() -> [PlaybackTrack] {
        searchState.lyricsMatches.map { $0.track.playbackTrack(paths: environment.paths) }
    }

    func loadHistory() {
        var seen = Set<String>()
        searchHistory = historyStore.load().filter { seen.insert($0).inserted }
        applyHistorySnapshot(animating: false)
        updateHistoryVisibility()
    }

    func saveQuery(_ query: String) {
        searchHistory = historyStore.record(query, in: searchHistory)
        applyHistorySnapshot(animating: false)
    }

    func clearHistory() {
        searchHistory.removeAll()
        historyStore.clear()
        applyHistorySnapshot(animating: false)
        updateHistoryVisibility()
    }

    func applyHistorySnapshot(animating: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        if !searchHistory.isEmpty {
            snapshot.appendSections([0])
            snapshot.appendItems(searchHistory, toSection: 0)
        }
        historyDataSource.apply(snapshot, animatingDifferences: animating)
    }

    func updateHistoryVisibility() {
        let hasQuery = !(searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        historyTableView.isHidden = hasQuery
        tableView.isHidden = !hasQuery
    }
}

// MARK: - Search Table Components

@MainActor
final class SearchHistoryCell: TableBaseCell {}

@MainActor
final class ShowMoreCell: TableBaseCell {
    private let label: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .tintColor
        label.textAlignment = .center
        label.text = String(localized: "Show More")
        return label
    }()

    private let spinner: UIActivityIndicatorView = {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.hidesWhenStopped = true
        return spinner
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(label)
        contentView.addSubview(spinner)

        label.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.top.bottom.equalToSuperview().inset(InterfaceStyle.Spacing.small)
        }
        spinner.snp.makeConstraints { $0.center.equalToSuperview() }
    }

    func configure(isLoading: Bool) {
        label.isHidden = isLoading
        if isLoading {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        spinner.stopAnimating()
        label.isHidden = false
    }
}

@MainActor
final class SearchSectionHeaderView: UITableViewHeaderFooterView {
    static let reuseID = "SearchSectionHeaderView"

    private let accessoryButton: UIButton = {
        let button = UIButton(type: .system)
        button.titleLabel?.font = .systemFont(ofSize: 15)
        button.isHidden = true
        return button
    }()

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        contentView.addSubview(accessoryButton)
        accessoryButton.snp.makeConstraints { make in
            make.trailing.equalTo(contentView.layoutMarginsGuide.snp.trailing)
            make.centerY.equalToSuperview()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func configure(title: String, accessoryTitle: String? = nil) {
        var config = defaultContentConfiguration()
        config.text = title
        config.textProperties.font = .systemFont(ofSize: 20, weight: .bold)
        config.textProperties.color = .label
        contentConfiguration = config

        accessoryButton.setTitle(accessoryTitle, for: .normal)
        accessoryButton.isHidden = accessoryTitle == nil
    }

    func setAccessoryAction(_ action: UIAction) {
        accessoryButton.removeTarget(nil, action: nil, for: .allEvents)
        accessoryButton.addAction(action, for: .touchUpInside)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        accessoryButton.removeTarget(nil, action: nil, for: .allEvents)
        accessoryButton.isHidden = true
    }
}
