//
//  SearchViewController+Search.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import SubsonicClientKit
import UIKit

extension SearchViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        debounceTask?.cancel()
        let query = searchController.searchBar.text ?? ""
        updateHistoryVisibility()
        debounceTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            self?.performSearch(query: query)
        }
    }
}

extension SearchViewController {
    func performSearch(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchTask?.cancel()
            let hadResults = resetSearchState()
            applyResultsSnapshot(crossDissolve: hadResults)
            updateHistoryVisibility()
            return
        }
        guard trimmed != searchState.currentQuery || (!searchState.hasResults && !searchState.isSearching) else {
            return
        }

        searchTask?.cancel()
        searchState.reset()
        searchState.currentQuery = trimmed
        searchState.isSearching = true
        applySnapshot(animating: false)

        let apiClient = apiClient
        let songPageSize = songPageSize
        let mediaPageSize = mediaPageSize
        let lyricsPageSize = lyricsPageSize
        searchTask = Task { [weak self] in
            guard let self else { return }
            // Lyrics search is local-only and must survive remote failures, so
            // it runs alongside the throwing remote requests.
            async let pendingLyricsMatches = lyricsSearchService.search(query: trimmed, limit: lyricsPageSize)
            do {
                async let pendingSongs = apiClient.searchSongs(query: trimmed, limit: songPageSize, offset: 0)
                async let pendingAlbums = apiClient.searchAlbums(query: trimmed, limit: mediaPageSize, offset: 0)
                let (newSongs, newAlbums) = try await (pendingSongs, pendingAlbums)
                let lyricsMatches = await pendingLyricsMatches
                guard !Task.isCancelled else { return }

                let hadPreviousResults = searchState.hasResults
                updateInitialResults(query: trimmed, songs: newSongs, albums: newAlbums, lyricsMatches: lyricsMatches)
                applyResultsSnapshot(crossDissolve: hadPreviousResults)
                saveQuery(trimmed)
            } catch {
                let lyricsMatches = await pendingLyricsMatches
                guard !Task.isCancelled else { return }
                searchState.isSearching = false
                searchState.lyricsMatches = lyricsMatches
                searchState.searchError = error.localizedDescription
                applySnapshot(animating: false)
                AppLog.error(self, "Search failed: \(error.localizedDescription)")
            }
        }
    }

    func resetSearchState() -> Bool {
        let hadResults = searchState.hasResults
        searchState.reset()
        return hadResults
    }

    func updateInitialResults(
        query: String,
        songs: [CatalogSong],
        albums: [CatalogAlbum],
        lyricsMatches: [LyricsSearchService.Match] = [],
    ) {
        searchState.songs.applyPage(songs, pageSize: songPageSize) {
            deduplicated($0, label: "song", source: "initial")
        }
        searchState.albums.applyPage(albums, pageSize: mediaPageSize) {
            deduplicated($0, label: "album", source: "initial")
        }
        searchState.lyricsMatches = lyricsMatches
        searchState.currentQuery = query
        searchState.isSearching = false
        searchState.searchError = nil
        searchState.loadingMore = []
        reorderSections()
    }

    func reorderSections() {
        let query = searchState.currentQuery.lowercased()
        func score(names: [String]) -> Int {
            var best = 0
            for name in names {
                let lowered = name.lowercased()
                if lowered == query {
                    return 3
                }
                if lowered.hasPrefix(query) {
                    best = max(best, 2)
                } else if lowered.contains(query) {
                    best = max(best, 1)
                }
            }
            return best
        }

        let songScore = score(names: searchState.songs.items.map(\.attributes.name))
        let albumScore = score(names: searchState.albums.items.map(\.attributes.name))
        func sectionScore(_ section: SearchSection) -> Int {
            switch section {
            case .songs: songScore
            case .albums: albumScore
            // Lyrics matches never match by name, so they sort after name-matched sections.
            case .lyrics: 0
            }
        }

        searchState.sectionOrder = SearchSection.resultSections.sorted { lhs, rhs in
            let lhsScore = sectionScore(lhs)
            let rhsScore = sectionScore(rhs)
            if lhsScore != rhsScore {
                return lhsScore > rhsScore
            }
            return lhs.tieBreakerOrder < rhs.tieBreakerOrder
        }
    }

    func loadMore(section: SearchSection) {
        guard section == .songs || section == .albums,
              !searchState.loadingMore.contains(section)
        else { return }

        searchState.loadingMore.insert(section)
        var snapshot = diffableDataSource.snapshot()
        snapshot.reconfigureItems([.showMore(section)])
        diffableDataSource.apply(snapshot, animatingDifferences: true)

        let query = searchState.currentQuery
        let apiClient = apiClient
        Task { [weak self] in
            guard let self else { return }
            do {
                switch section {
                case .songs:
                    let items = try await apiClient.searchSongs(
                        query: query,
                        limit: songPageSize,
                        offset: searchState.songs.offset,
                    )
                    guard searchState.currentQuery == query else { return }
                    searchState.songs.applyPage(items, pageSize: songPageSize, append: true) {
                        deduplicated($0, label: "song", source: "pagination")
                    }
                case .albums:
                    let items = try await apiClient.searchAlbums(
                        query: query,
                        limit: mediaPageSize,
                        offset: searchState.albums.offset,
                    )
                    guard searchState.currentQuery == query else { return }
                    searchState.albums.applyPage(items, pageSize: mediaPageSize, append: true) {
                        deduplicated($0, label: "album", source: "pagination")
                    }
                case .lyrics:
                    return
                }
                searchState.loadingMore.remove(section)
                applySnapshot()
            } catch {
                AppLog.error(self, "Load more failed: \(error.localizedDescription)")
                searchState.loadingMore.remove(section)
                applySnapshot()
            }
        }
    }

    private func applyResultsSnapshot(crossDissolve: Bool) {
        if crossDissolve {
            Interface.transition(with: tableView, duration: 0.2) {
                self.applySnapshot(animating: false)
            }
        } else {
            applySnapshot(animating: false)
        }
    }

    func deduplicated<T: Identifiable>(_ items: [T], label: String, source: String) -> [T] where T.ID == String {
        var seen = Set<String>()
        var uniqueItems: [T] = []
        uniqueItems.reserveCapacity(items.count)

        for item in items where seen.insert(item.id).inserted {
            uniqueItems.append(item)
        }

        let duplicateCount = items.count - uniqueItems.count
        if duplicateCount > 0 {
            AppLog.warning(self, "Dropped duplicate \(label) search results count=\(duplicateCount) source=\(source)")
        }

        return uniqueItems
    }
}
