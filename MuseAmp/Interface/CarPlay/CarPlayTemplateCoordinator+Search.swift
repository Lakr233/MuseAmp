//
//  CarPlayTemplateCoordinator+Search.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

#if canImport(CarPlay) && !targetEnvironment(macCatalyst)
    import CarPlay
    import UIKit

    extension CarPlayTemplateCoordinator {
        /// Search typing state. Each keystroke is answered: a pending answer
        /// is given the latest results when the next keystroke replaces it.
        struct SearchState {
            var debounceTask: Task<Void, Never>?
            var pendingCompletion: (([CPListItem]) -> Void)?
            var results: [CPListItem] = []

            mutating func cancel() {
                debounceTask?.cancel()
                debounceTask = nil
                pendingCompletion?(results)
                pendingCompletion = nil
            }
        }

        /// The search template is offered to audio apps from iOS 27, and
        /// only while the iPhone shows Search, which needs a configured
        /// server. Results come from the music on this device.
        var wantsSearchTab: Bool {
            guard #available(iOS 27.0, *) else {
                return false
            }
            return provider.isSearchAvailable
        }

        func makeSearchTab() -> CPTemplate? {
            guard wantsSearchTab else {
                return nil
            }
            let search = CPSearchTemplate()
            search.delegate = self
            if !Self.tabsShowSymbolsOnly {
                search.tabTitle = String(localized: "Search")
            }
            search.tabImage = UIImage(systemName: "magnifyingglass")
            return search
        }

        func searchResultItems(for query: String) -> [CPListItem] {
            let playingTrackID = playingTrackID
            let rows = provider.searchResults(
                query: query,
                maximumCount: Int(CPListTemplate.maximumItemCount),
            )
            let items = rows.map { makeItem(for: $0, playingTrackID: playingTrackID) }
            let pixelSize = artworkPixelSize
            Task { @MainActor [weak self] in
                for (item, row) in zip(items, rows) where row.artwork.needsLoading {
                    guard let self,
                          artworkLoader.cachedImage(for: row.artwork, pixelSize: pixelSize) == nil,
                          let image = await artworkLoader.image(for: row.artwork, pixelSize: pixelSize)
                    else {
                        continue
                    }
                    item.setImage(image)
                }
            }
            return items
        }
    }

    extension CarPlayTemplateCoordinator: CPSearchTemplateDelegate {
        func searchTemplate(
            _: CPSearchTemplate,
            updatedSearchText searchText: String,
            completionHandler: @escaping ([CPListItem]) -> Void,
        ) {
            searchState.cancel()
            searchState.pendingCompletion = completionHandler
            searchState.debounceTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(nanoseconds: 300_000_000)
                } catch {
                    return
                }
                guard let self else { return }
                let items = searchResultItems(for: searchText)
                searchState.results = items
                searchState.debounceTask = nil
                let completion = searchState.pendingCompletion
                searchState.pendingCompletion = nil
                completion?(items)
            }
        }

        func searchTemplate(
            _: CPSearchTemplate,
            selectedResult item: CPListItem,
            completionHandler: @escaping () -> Void,
        ) {
            guard let row = item.userInfo as? CarPlayRow else {
                completionHandler()
                return
            }
            handle(row.action, completion: completionHandler)
        }
    }
#endif
