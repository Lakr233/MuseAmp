//
//  SearchViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import MuseAmpDatabaseKit
import SnapKit
import UIKit

nonisolated enum SearchSection: Hashable {
    case albums
    case songs
    case lyrics

    static let resultSections: [SearchSection] = [.albums, .songs, .lyrics]

    var title: String {
        switch self {
        case .albums: String(localized: "Albums")
        case .songs: String(localized: "Songs")
        case .lyrics: String(localized: "Lyrics")
        }
    }

    var tieBreakerOrder: Int {
        switch self {
        case .songs: 0
        case .albums: 1
        case .lyrics: 2
        }
    }
}

nonisolated enum SearchItem: Hashable {
    case song(String)
    case album(String)
    case lyricsMatch(String)
    case showMore(SearchSection)
}

private nonisolated enum SearchFocus {
    /// Covers the appearance a fold or unfold triggers, which lands within
    /// a run loop turn or two of the swap.
    static let layoutSwapSuppression: TimeInterval = 1.0
}

@MainActor
class SearchViewController: UIViewController {
    typealias Section = SearchSection

    let environment: AppEnvironment
    let searchController = UISearchController(searchResultsController: nil)
    let tableView = UITableView(frame: UIScreen.main.bounds, style: .plain)
    let apiClient: APIClient

    let songPageSize = 10
    let mediaPageSize = 5
    let lyricsPageSize = 20

    var searchState = SearchResultsState()
    var searchTask: Task<Void, Never>?
    var debounceTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    lazy var menus = MediaMenuDependencies(environment: environment, viewController: self, includesExport: false)
    lazy var lyricsSearchService = LyricsSearchService(
        database: environment.libraryDatabase,
        lyricsCacheStore: environment.lyricsCacheStore,
    )

    let historyStore = SearchHistoryStore()
    let historyTableView = UITableView(frame: UIScreen.main.bounds, style: .plain)
    var searchHistory: [String] = []
    /// Until then an appearance leaves the search field unfocused. Set when
    /// a fold or unfold carries the Search section into a new layout, so the
    /// keyboard does not come up by itself (over a restored Now Playing).
    /// A deadline rather than a one-shot flag: the new layout may show this
    /// screen just before or just after the root asks, and a flag nothing
    /// consumed would swallow a later, user-driven appearance.
    private var automaticFocusSuppressedUntil: Date = .distantPast

    private let loadingIndicator: UIActivityIndicatorView = {
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.hidesWhenStopped = true
        return spinner
    }()

    private lazy var loadingContainerView: UIView = {
        let container = UIView()
        container.addSubview(loadingIndicator)
        loadingIndicator.snp.makeConstraints { $0.center.equalToSuperview() }
        return container
    }()

    private let errorLabel: UILabel = {
        let label = UILabel()
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        return label
    }()

    private lazy var errorContainerView: UIView = {
        let container = UIView()
        container.addSubview(errorLabel)
        errorLabel.snp.makeConstraints { make in
            make.centerY.equalToSuperview()
            make.leading.trailing.equalTo(container.safeAreaLayoutGuide).inset(16)
        }
        return container
    }()

    lazy var diffableDataSource: UITableViewDiffableDataSource<SearchSection, SearchItem> = {
        let ds = UITableViewDiffableDataSource<SearchSection, SearchItem>(tableView: tableView) { [weak self] tableView, indexPath, item in
            guard let self else { return UITableViewCell() }
            return cell(for: tableView, at: indexPath, item: item)
        }
        ds.defaultRowAnimation = .fade
        return ds
    }()

    lazy var historyDataSource = UITableViewDiffableDataSource<Int, String>(tableView: historyTableView) { tableView, indexPath, query in
        let cell = tableView.dequeueReusableCell(withIdentifier: SearchHistoryCell.reuseID, for: indexPath)
        var config = cell.defaultContentConfiguration()
        config.image = UIImage(systemName: "clock.arrow.circlepath")
        config.text = query
        config.imageProperties.tintColor = .secondaryLabel
        cell.contentConfiguration = config
        return cell
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        apiClient = environment.apiClient
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Search")
        view.backgroundColor = .systemBackground
        configureSearchController()
        configureTableView()
        configureHistoryTableView()
        loadHistory()

        LibraryUI.observeCleanSongTitle(in: &cancellables) { [weak self] in
            LibraryUI.reconfigureAllItems(in: self?.diffableDataSource)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard automaticFocusSuppressedUntil.timeIntervalSinceNow <= 0 else {
            AppLog.info(self, "viewDidAppear skipping automatic search field focus after a layout swap")
            return
        }
        if !searchController.isActive, searchController.searchBar.text?.isEmpty != false {
            searchController.searchBar.becomeFirstResponder()
        }
    }

    /// Called by the root when a layout swap carries this screen into the
    /// new layout. Keeps the field from focusing itself for a moment and
    /// drops focus it already took.
    func suppressAutomaticFocusForLayoutSwap() {
        automaticFocusSuppressedUntil = Date().addingTimeInterval(SearchFocus.layoutSwapSuppression)
        searchController.searchBar.endEditing(true)
    }

    private func configureSearchController() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = String(localized: "Songs, Albums, Lyrics")
        searchController.searchBar.accessibilityIdentifier = "search.bar"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        if #available(iOS 26.0, *) {
            navigationItem.searchBarPlacementAllowsToolbarIntegration = false
        }
        navigationItem.preferredSearchBarPlacement = .stacked
        definesPresentationContext = true
    }

    private func configureTableView() {
        tableView.delegate = self
        tableView.register(AmSongCell.self, forCellReuseIdentifier: AmSongCell.reuseID)
        tableView.register(AmMediaCell.self, forCellReuseIdentifier: AmMediaCell.reuseID)
        tableView.register(ShowMoreCell.self, forCellReuseIdentifier: ShowMoreCell.reuseID)
        tableView.register(SearchSectionHeaderView.self, forHeaderFooterViewReuseIdentifier: SearchSectionHeaderView.reuseID)
        tableView.accessibilityIdentifier = "search.results"
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.separatorStyle = .none
        tableView.sectionHeaderTopPadding = 0
        tableView.applySoftEdgeEffects()
        view.addSubview(tableView)
        tableView.snp.makeConstraints { $0.edges.equalToSuperview() }
        tableView.dataSource = diffableDataSource
    }

    private func configureHistoryTableView() {
        historyTableView.delegate = self
        historyTableView.register(SearchHistoryCell.self, forCellReuseIdentifier: SearchHistoryCell.reuseID)
        historyTableView.register(SearchSectionHeaderView.self, forHeaderFooterViewReuseIdentifier: SearchSectionHeaderView.reuseID)
        historyTableView.separatorStyle = .none
        historyTableView.sectionHeaderTopPadding = 0
        historyTableView.keyboardDismissMode = .onDrag
        historyTableView.clipsToBounds = true
        historyTableView.applySoftEdgeEffects()
        view.addSubview(historyTableView)
        historyTableView.snp.makeConstraints { $0.edges.equalToSuperview() }
        historyTableView.dataSource = historyDataSource
    }

    private func cell(for tableView: UITableView, at indexPath: IndexPath, item: SearchItem) -> UITableViewCell {
        switch item {
        case let .song(id):
            let cell = tableView.dequeueReusableCell(withIdentifier: AmSongCell.reuseID, for: indexPath) as! AmSongCell
            if let song = searchState.songs.items.first(where: { $0.id == id }) {
                let subtitle = [song.attributes.artistName, song.attributes.albumName]
                    .compactMap(\.self)
                    .joinedForDisplay
                let title = song.attributes.name.sanitizedTrackTitle
                cell.configure(content: SongRowContent(
                    title: title,
                    subtitle: subtitle.nilIfEmpty,
                    trailingText: song.attributes.durationInMillis.map { formattedDuration(millis: $0) },
                    artworkURL: apiClient.mediaURL(from: song.attributes.artwork?.url, width: 88, height: 88),
                ))
                cell.applySearchHighlight(title: title, subtitle: subtitle, query: searchState.currentQuery)
            }
            cell.accessibilityIdentifier = "search.result.songs.\(indexPath.row)"
            return cell

        case let .album(id):
            let cell = tableView.dequeueReusableCell(withIdentifier: AmMediaCell.reuseID, for: indexPath) as! AmMediaCell
            if let album = searchState.albums.items.first(where: { $0.id == id }) {
                cell.configure(content: MediaRowContent(
                    title: album.attributes.name,
                    subtitle: album.attributes.artistName,
                    placeholderIcon: "square.stack.fill",
                ))
                cell.loadArtwork(url: apiClient.mediaURL(from: album.attributes.artwork?.url, width: 88, height: 88))
                cell.applySearchHighlight(
                    title: album.attributes.name,
                    subtitle: album.attributes.artistName,
                    query: searchState.currentQuery,
                    subtitleFontSize: 14,
                )
            }
            cell.accessibilityIdentifier = "search.result.albums.\(indexPath.row)"
            return cell

        case let .lyricsMatch(id):
            let cell = tableView.dequeueReusableCell(withIdentifier: AmSongCell.reuseID, for: indexPath) as! AmSongCell
            if let match = searchState.lyricsMatches.first(where: { $0.track.trackID == id }) {
                let track = match.track
                let subtitle = [match.matchedLine, track.artistName].joinedForDisplay
                cell.configure(content: SongRowContent(
                    title: track.title.sanitizedTrackTitle,
                    subtitle: subtitle.nilIfEmpty,
                    trailingText: track.durationSeconds > 0
                        ? formattedDuration(millis: Int((track.durationSeconds * 1000).rounded()))
                        : nil,
                    artworkURL: environment.paths.cachedArtworkURL(for: track.trackID),
                ))
                cell.applySearchHighlight(subtitle: subtitle, query: searchState.currentQuery)
            }
            cell.accessibilityIdentifier = "search.result.lyrics.\(indexPath.row)"
            return cell

        case let .showMore(section):
            let cell = tableView.dequeueReusableCell(withIdentifier: ShowMoreCell.reuseID, for: indexPath) as! ShowMoreCell
            cell.configure(isLoading: searchState.loadingMore.contains(section))
            return cell
        }
    }

    func applySnapshot(animating: Bool = true) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, SearchItem>()

        if !searchState.isSearching {
            for section in searchState.sectionOrder {
                switch section {
                case .albums where !searchState.albums.items.isEmpty:
                    snapshot.appendSections([.albums])
                    snapshot.appendItems(searchState.albums.items.map { .album($0.id) }, toSection: .albums)
                    if searchState.albums.hasMore {
                        snapshot.appendItems([.showMore(.albums)], toSection: .albums)
                    }
                case .songs where !searchState.songs.items.isEmpty:
                    snapshot.appendSections([.songs])
                    snapshot.appendItems(searchState.songs.items.map { .song($0.id) }, toSection: .songs)
                    if searchState.songs.hasMore {
                        snapshot.appendItems([.showMore(.songs)], toSection: .songs)
                    }
                case .lyrics where !searchState.lyricsMatches.isEmpty:
                    snapshot.appendSections([.lyrics])
                    snapshot.appendItems(
                        searchState.lyricsMatches.map { .lyricsMatch($0.track.trackID) },
                        toSection: .lyrics,
                    )
                default:
                    break
                }
            }
        }

        let showMoreItems = snapshot.itemIdentifiers.filter {
            if case .showMore = $0 {
                return true
            }
            return false
        }
        if !showMoreItems.isEmpty {
            snapshot.reconfigureItems(showMoreItems)
        }
        diffableDataSource.apply(snapshot, animatingDifferences: animating)

        if searchState.isSearching {
            loadingIndicator.startAnimating()
            tableView.backgroundView = loadingContainerView
        } else {
            loadingIndicator.stopAnimating()
            if let errorMessage = searchState.searchError, !searchState.hasResults {
                errorLabel.text = errorMessage
                tableView.backgroundView = errorContainerView
            } else {
                tableView.backgroundView = nil
            }
        }
    }
}
