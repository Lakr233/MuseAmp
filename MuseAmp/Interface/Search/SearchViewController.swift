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

nonisolated enum SearchTableSection: Hashable {
    case results(SearchSectionKind)
    case status
}

nonisolated enum SearchTableItem: Hashable {
    case row(SearchRowID)
    case status
}

private nonisolated enum Timing {
    /// Covers the appearance a fold or unfold triggers, which lands within
    /// a run loop turn or two of the swap.
    static let layoutSwapSuppression: TimeInterval = 1.0
    /// A wait shorter than this shows no spinner.
    static let spinnerDelay: UInt64 = 300_000_000
    static let announcementDelay: UInt64 = 1_000_000_000
    static let dissolve: TimeInterval = 0.2
}

/// The one search of the app. It shows the state of the environment's
/// `SearchSession` and holds none of its own, so the compact and the sidebar
/// layout show the same query, scope and position after a fold.
@MainActor
final class SearchViewController: UIViewController {
    nonisolated enum Content: Equatable {
        case history
        case results
        case message(SearchMessageView.Message)

        init(_ state: SearchViewState, hasRows: Bool) {
            if state.query == nil {
                self = state.history.isEmpty ? .message(.hint) : .history
            } else if hasRows {
                self = .results
            } else if state.isEmptyResult {
                self = .message(.noResults(state.activity))
            } else {
                self = .message(.pending(state.activity))
            }
        }

        var isPending: Bool {
            if case .message(.pending) = self {
                return true
            }
            return false
        }
    }

    let environment: AppEnvironment
    let session: SearchSession
    let searchController = UISearchController(searchResultsController: nil)
    let scopeBar = SearchScopeBar()
    /// Grouped, so that section headers scroll away: the field and the scope
    /// row above them stay, and a third fixed row would be too much.
    let resultsTableView = UITableView(frame: UIScreen.main.bounds, style: .grouped)
    let historyTableView = UITableView(frame: UIScreen.main.bounds, style: .grouped)
    let messageView = SearchMessageView(frame: UIScreen.main.bounds)

    private let contentContainer = UIView()
    private let keyboardSpacer = UIView()

    /// What is on screen now.
    private(set) var presented = SearchViewState()
    private(set) var content: Content = .message(.hint)
    private(set) var rowsByID: [SearchRowID: SearchRow] = [:]

    private var presentationTask: Task<Void, Never>?
    private var spinnerTask: Task<Void, Never>?
    private var announcementTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var resultsWidth: CGFloat = 0

    /// Until then an appearance leaves the search field unfocused. Set when
    /// a fold or unfold carries the Search section into a new layout, so the
    /// keyboard does not come up by itself (over a restored Now Playing).
    /// A deadline rather than a one-shot flag: the new layout may show this
    /// screen just before or just after the root asks, and a flag nothing
    /// consumed would swallow a later, user-driven appearance.
    private var automaticFocusSuppressedUntil: Date = .distantPast
    private var hasAppeared = false
    private var isPresentingSearch = false
    /// UIKit focuses the field again right after the presentation of the
    /// search controller, also when a row was chosen in the meantime.
    private var refusesFocus = false
    /// Command-F arrived before the screen did.
    private var focusesFieldOnAppearance = false
    /// The other layout scrolled the results since this one showed them.
    private var restoresScrollAnchor = true
    /// Results that came while a long-press menu was open.
    private var heldResults: (sections: [SearchResultSection], activity: SearchActivity, isNewScope: Bool)?

    lazy var menus = MenuHost(environment: environment, viewController: self, place: MenuPlace(.search))
    lazy var albumMenuProvider = AlbumContextMenuProvider(environment: environment, menus: menus)
    lazy var artistMenuProvider = ArtistContextMenuProvider(environment: environment, menus: menus)
    lazy var playlistMenuProvider = PlaylistContextMenuProvider(
        playlistStore: environment.playlistStore,
        viewController: self,
    )
    lazy var playlistTransferCoordinator = PlaylistTransferCoordinator(viewController: self, environment: environment)

    lazy var resultsDataSource: UITableViewDiffableDataSource<SearchTableSection, SearchTableItem> = {
        let dataSource = UITableViewDiffableDataSource<SearchTableSection, SearchTableItem>(
            tableView: resultsTableView,
        ) { [weak self] tableView, indexPath, item in
            self?.cell(in: tableView, at: indexPath, for: item) ?? UITableViewCell()
        }
        dataSource.defaultRowAnimation = .fade
        return dataSource
    }()

    lazy var historyDataSource: UITableViewDiffableDataSource<Int, String> = {
        let dataSource = UITableViewDiffableDataSource<Int, String>(
            tableView: historyTableView,
        ) { tableView, indexPath, query in
            let cell = tableView.dequeueReusableCell(withIdentifier: SearchHistoryCell.reuseID, for: indexPath)
            (cell as? SearchHistoryCell)?.configure(query: query)
            return cell
        }
        dataSource.defaultRowAnimation = .fade
        return dataSource
    }()

    init(environment: AppEnvironment) {
        self.environment = environment
        session = environment.searchSession
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    deinit {
        presentationTask?.cancel()
        spinnerTask?.cancel()
        announcementTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Search")
        view.backgroundColor = .systemBackground
        configureSearchController()
        configureContent()
        configureScopeBar()
        configureMenus()
        present(session.state, animated: false)
        observeChanges()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        session.activate()
        syncSearchField(with: session.state)
        present(session.state, animated: false)
        view.layoutIfNeeded()
        restoreScrollAnchorIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        if focusesFieldOnAppearance {
            focusesFieldOnAppearance = false
            focusField(selectingText: true)
            return
        }
        // A query from the other layout.
        if session.state.query != nil {
            activateSearchController()
        }
        guard automaticFocusSuppressedUntil.timeIntervalSinceNow <= 0 else {
            AppLog.info(self, "viewDidAppear skipping automatic search field focus after a layout swap")
            return
        }
        if session.state.query == nil, searchController.searchBar.text?.isEmpty != false {
            focusField(selectingText: false)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hasAppeared = false
        isPresentingSearch = false
        refusesFocus = false
        // A menu open now may never report its end (L4).
        menus.releaseContextMenuHold()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        menus.releaseContextMenuHold()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateContentInsets()
        // Long lyric lines are shortened to the width of the table.
        if resultsWidth != resultsTableView.bounds.width {
            resultsWidth = resultsTableView.bounds.width
            reconfigureVisibleContent()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard let previousTraitCollection,
              previousTraitCollection.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory
              || previousTraitCollection.accessibilityContrast != traitCollection.accessibilityContrast
        else { return }
        // The rows get the new traits after this screen does.
        Task { @MainActor [weak self] in self?.reconfigureVisibleContent() }
    }

    // MARK: - Setup

    private func configureSearchController() {
        searchController.searchResultsUpdater = self
        searchController.delegate = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.delegate = self
        searchController.searchBar.placeholder = String(localized: "Songs, Albums, Artists, Lyrics")
        searchController.searchBar.accessibilityIdentifier = "search.bar"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        if #available(iOS 26.0, *) {
            navigationItem.searchBarPlacementAllowsToolbarIntegration = false
        }
        navigationItem.preferredSearchBarPlacement = .stacked
        definesPresentationContext = true
    }

    private func configureContent() {
        view.addSubview(contentContainer)
        contentContainer.snp.makeConstraints { $0.edges.equalToSuperview() }
        for scrollView in [resultsTableView, historyTableView, messageView] {
            contentContainer.addSubview(scrollView)
            scrollView.snp.makeConstraints { $0.edges.equalToSuperview() }
        }

        for tableView in [resultsTableView, historyTableView] {
            tableView.delegate = self
            tableView.backgroundColor = .systemBackground
            tableView.separatorStyle = .none
            tableView.rowHeight = UITableView.automaticDimension
            tableView.sectionHeaderHeight = UITableView.automaticDimension
            tableView.sectionHeaderTopPadding = 0
            tableView.keyboardDismissMode = .onDrag
            tableView.register(
                SearchSectionHeaderView.self,
                forHeaderFooterViewReuseIdentifier: SearchSectionHeaderView.reuseID,
            )
            tableView.applySoftEdgeEffects()
        }
        resultsTableView.estimatedRowHeight = 60
        resultsTableView.accessibilityIdentifier = "search.results"
        resultsTableView.register(SearchSongCell.self, forCellReuseIdentifier: SearchSongCell.reuseID)
        resultsTableView.register(SearchMediaCell.self, forCellReuseIdentifier: SearchMediaCell.reuseID)
        resultsTableView.register(PlaylistCell.self, forCellReuseIdentifier: PlaylistCell.reuseID)
        resultsTableView.register(SearchLyricsCell.self, forCellReuseIdentifier: SearchLyricsCell.reuseID)
        resultsTableView.register(SearchLyricsPassageCell.self, forCellReuseIdentifier: SearchLyricsPassageCell.reuseID)
        resultsTableView.register(SearchMoreLyricsCell.self, forCellReuseIdentifier: SearchMoreLyricsCell.reuseID)
        resultsTableView.register(SearchStatusCell.self, forCellReuseIdentifier: SearchStatusCell.reuseID)
        resultsTableView.dataSource = resultsDataSource

        historyTableView.estimatedRowHeight = 44
        historyTableView.accessibilityIdentifier = "search.history"
        historyTableView.register(SearchHistoryCell.self, forCellReuseIdentifier: SearchHistoryCell.reuseID)
        historyTableView.dataSource = historyDataSource

        messageView.onRetry = { [weak self] in self?.session.retryServer() }

        // Follows the keyboard, so a change of its height lays this view out.
        keyboardSpacer.isHidden = true
        view.addSubview(keyboardSpacer)
        keyboardSpacer.snp.makeConstraints { make in
            make.leading.trailing.bottom.equalToSuperview()
        }
        keyboardSpacer.topAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor).isActive = true
    }

    private func configureScopeBar() {
        scopeBar.alpha = 0
        scopeBar.onSelect = { [weak self] scope in self?.selectScope(scope) }
        view.addSubview(scopeBar)
        scopeBar.snp.makeConstraints { make in
            make.top.leading.trailing.equalTo(view.safeAreaLayoutGuide)
        }
        guard #available(iOS 26.0, *) else {
            scopeBar.backgroundColor = .systemBackground
            return
        }
        let interaction = UIScrollEdgeElementContainerInteraction()
        interaction.scrollView = resultsTableView
        interaction.edge = .top
        scopeBar.addInteraction(interaction)
    }

    private func observeChanges() {
        session.statePublisher
            .dropFirst()
            .sink { [weak self] state in self?.stateDidChange(state) }
            .store(in: &cancellables)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleArtworkDidUpdate(_:)),
            name: .artworkDidUpdate,
            object: nil,
        )
    }

    @objc private func handleArtworkDidUpdate(_ notification: Notification) {
        guard let trackIDs = notification.userInfo?[AppNotificationUserInfoKey.trackIDs] as? [String],
              !trackIDs.isEmpty
        else { return }
        let updated = Set(trackIDs)
        reconfigureRows { $0.artworkTrackID.map(updated.contains) ?? false }
    }

    // MARK: - Input

    func selectScope(_ scope: SearchScope) {
        session.selectScope(scope)
    }

    /// With a query the field takes the place of the title. This does not
    /// bring up the keyboard.
    private func activateSearchController() {
        guard !searchController.isActive else { return }
        searchController.isActive = true
    }

    func runHistoryEntry(_ query: String) {
        activateSearchController()
        searchController.searchBar.text = query
        session.updateText(query, isComposing: false)
        session.commit()
        dismissKeyboard()
    }

    func dismissKeyboard() {
        refusesFocus = isPresentingSearch
        searchController.searchBar.resignFirstResponder()
    }

    /// Tapping Search again goes one step back each time: to this screen, to
    /// the top of the list, to the field.
    func handleReselection(animated: Bool) {
        if let navigationController, navigationController.viewControllers.count > 1 {
            navigationController.popToRootViewController(animated: animated)
            return
        }
        let scrollView = visibleScrollView
        guard scrollView.contentOffset.y > -scrollView.adjustedContentInset.top + 1 else {
            focusField(selectingText: false)
            return
        }
        scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.adjustedContentInset.top), animated: animated)
        session.scrollAnchor = nil
    }

    /// Command-F. Works before the screen has appeared too.
    func focusSearchField() {
        navigationController?.popToRootViewController(animated: false)
        guard hasAppeared else {
            focusesFieldOnAppearance = true
            return
        }
        focusField(selectingText: true)
    }

    private func focusField(selectingText: Bool) {
        refusesFocus = false
        automaticFocusSuppressedUntil = .distantPast
        searchController.searchBar.becomeFirstResponder()
        if selectingText {
            searchController.searchBar.searchTextField.selectAll(nil)
        }
    }

    /// Called by the root when a layout swap carries this screen into the
    /// new layout. Keeps the field from focusing itself for a moment, drops
    /// focus it already took, and shows the rows the old layout showed.
    func suppressAutomaticFocusForLayoutSwap() {
        automaticFocusSuppressedUntil = Date().addingTimeInterval(Timing.layoutSwapSuppression)
        searchController.searchBar.endEditing(true)
        restoresScrollAnchor = true
        if viewIfLoaded?.window != nil {
            restoreScrollAnchorIfNeeded()
        }
    }

    // MARK: - State

    private func stateDidChange(_ state: SearchViewState) {
        // The layout that is not on screen catches up when it appears.
        guard view.window != nil else { return }
        syncSearchField(with: state)
        render(state)
    }

    private func syncSearchField(with state: SearchViewState) {
        let searchBar = searchController.searchBar
        guard searchBar.searchTextField.markedTextRange == nil, searchBar.text != state.text else { return }
        searchBar.text = state.text
    }

    /// Shows `state`. The rows on screen stay while the first answer to a new
    /// query is on its way, which is a few milliseconds for the library.
    func render(_ state: SearchViewState) {
        presentationTask?.cancel()
        presentationTask = nil
        guard state.query != nil, !state.hasAnswer, state.sections.isEmpty, !content.isPending else {
            present(state, animated: true)
            return
        }
        presentationTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Timing.spinnerDelay)
            guard !Task.isCancelled, let self else { return }
            present(state, animated: true, showsSpinnerAtOnce: true)
        }
    }

    private func present(_ state: SearchViewState, animated: Bool, showsSpinnerAtOnce: Bool = false) {
        let previous = presented
        presented = state
        let isNewQuery = previous.query != state.query
        let isNewScope = previous.scope != state.scope
        let sections = visibleSections(of: state)
        let newContent = Content(state, hasRows: !sections.isEmpty)
        let opensOrCloses = (previous.query == nil) != (state.query == nil)
        let isOnScreen = view.window != nil

        scopeBar.select(state.scope, animated: animated)
        setScopeBarVisible(state.query != nil, animated: animated && isOnScreen)
        updateContentInsets()

        let changes = { [self] in
            if isNewQuery || isNewScope {
                scrollToTop(resultsTableView)
            }
            show(newContent, showsSpinnerAtOnce: showsSpinnerAtOnce)
            applyHistory(state.history, animated: animated && !opensOrCloses && content == .history)
            applyResults(
                sections,
                activity: state.activity,
                animated: animated && !isNewQuery,
                isNewScope: isNewScope,
            )
        }
        if animated, isOnScreen, opensOrCloses || isNewScope {
            Interface.transition(with: contentContainer, duration: Timing.dissolve, animations: changes)
        } else {
            changes()
        }
        scheduleAnnouncement(for: state)
    }

    /// Switching to a scope shows its rows out of All at once, until the full
    /// answer for the scope is there.
    private func visibleSections(of state: SearchViewState) -> [SearchResultSection] {
        guard state.query != nil else { return [] }
        return state.sections.filter { section in
            !section.rows.isEmpty && (state.scope == .all || section.kind.scope == state.scope)
        }
    }

    private func show(_ newContent: Content, showsSpinnerAtOnce: Bool) {
        let wasPending = content.isPending
        content = newContent
        resultsTableView.isHidden = newContent != .results
        historyTableView.isHidden = newContent != .history
        if case let .message(message) = newContent {
            messageView.show(message)
            messageView.isHidden = false
        } else {
            messageView.isHidden = true
        }
        setContentScrollView(visibleScrollView)

        guard newContent.isPending else {
            spinnerTask?.cancel()
            messageView.alpha = 1
            return
        }
        guard !wasPending else { return }
        spinnerTask?.cancel()
        messageView.alpha = showsSpinnerAtOnce ? 1 : 0
        guard !showsSpinnerAtOnce else { return }
        spinnerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Timing.spinnerDelay)
            guard !Task.isCancelled, let self, content.isPending else { return }
            Interface.quickAnimate { self.messageView.alpha = 1 }
        }
    }

    var visibleScrollView: UIScrollView {
        switch content {
        case .history: historyTableView
        case .results: resultsTableView
        case .message: messageView
        }
    }

    private func setScopeBarVisible(_ isVisible: Bool, animated: Bool) {
        let alpha: CGFloat = isVisible ? 1 : 0
        guard scopeBar.alpha != alpha else { return }
        guard animated else {
            scopeBar.alpha = alpha
            return
        }
        Interface.quickAnimate(duration: Timing.dissolve) { self.scopeBar.alpha = alpha }
    }

    // MARK: - Rows

    private func applyResults(
        _ sections: [SearchResultSection],
        activity: SearchActivity,
        animated: Bool,
        isNewScope: Bool,
    ) {
        // The rows stay put under an open long-press menu; the newest
        // results apply once it has gone (plan §8.1).
        if menus.isShowingContextMenu {
            let isHolding = heldResults != nil
            let isNewScope = isNewScope || heldResults?.isNewScope == true
            heldResults = (sections, activity, isNewScope)
            if !isHolding {
                menus.afterContextMenuCloses { [weak self] in
                    guard let self, let held = heldResults else { return }
                    heldResults = nil
                    applyResults(held.sections, activity: held.activity, animated: false, isNewScope: held.isNewScope)
                }
            }
            let keys = Set(sections.flatMap(\.rows).map(\.id.menuKey))
            menus.dismissContextMenu(in: resultsTableView) { keys.contains($0) }
            return
        }
        var snapshot = NSDiffableDataSourceSnapshot<SearchTableSection, SearchTableItem>()
        var rows: [SearchRowID: SearchRow] = [:]
        for section in sections where !snapshot.sectionIdentifiers.contains(.results(section.kind)) {
            snapshot.appendSections([.results(section.kind)])
            // One ID twice would end the app, whatever the engine says.
            let newRows = section.rows.filter { rows.updateValue($0, forKey: $0.id) == nil }
            snapshot.appendItems(newRows.map { .row($0.id) })
        }
        if !sections.isEmpty, activity != .none {
            snapshot.appendSections([.status])
            snapshot.appendItems([.status])
        }

        let current = resultsDataSource.snapshot()
        let previousRows = rowsByID
        rowsByID = rows
        guard !isNewScope else {
            // A section in both scopes would keep the header of the old one.
            resultsDataSource.applySnapshotUsingReloadData(snapshot)
            return
        }
        let currentItems = Set(current.itemIdentifiers)
        let changedItems = snapshot.itemIdentifiers.filter { item in
            guard currentItems.contains(item) else { return false }
            guard case let .row(id) = item else { return true }
            return previousRows[id] != rows[id]
        }
        if !changedItems.isEmpty {
            snapshot.reconfigureItems(changedItems)
        }

        // Only rows joining the ones on screen fade in. Anything else would
        // make the list move while someone types.
        let keepsRows = currentItems.subtracting([.status]).isSubset(of: snapshot.itemIdentifiers)
        let animates = animated && keepsRows && !currentItems.isEmpty && resultsTableView.window != nil
        resultsDataSource.apply(snapshot, animatingDifferences: animates)
        refreshVisibleHeaders()
    }

    private func applyHistory(_ history: [String], animated: Bool) {
        var seen = Set<String>()
        let entries = history.filter { seen.insert($0).inserted }
        guard entries != historyDataSource.snapshot().itemIdentifiers else { return }
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        if !entries.isEmpty {
            snapshot.appendSections([0])
            snapshot.appendItems(entries)
        }
        historyDataSource.apply(snapshot, animatingDifferences: animated && historyTableView.window != nil)
    }

    private func reconfigureVisibleContent() {
        LibraryUI.reconfigureAllItems(in: resultsDataSource)
    }

    private func reconfigureRows(where shouldReconfigure: (SearchRow) -> Bool) {
        var snapshot = resultsDataSource.snapshot()
        let items = snapshot.itemIdentifiers.filter { item in
            guard case let .row(id) = item, let row = rowsByID[id] else { return false }
            return shouldReconfigure(row)
        }
        guard !items.isEmpty else { return }
        snapshot.reconfigureItems(items)
        resultsDataSource.apply(snapshot, animatingDifferences: false)
    }

    /// One second after the rows settle, so that typing is not interrupted.
    private func scheduleAnnouncement(for state: SearchViewState) {
        announcementTask?.cancel()
        guard UIAccessibility.isVoiceOverRunning, state.query != nil, state.hasAnswer, !state.activity.isPending
        else { return }
        announcementTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Timing.announcementDelay)
            guard !Task.isCancelled, let self else { return }
            let count = rowsByID.keys.count { id in
                if case .moreLyrics = id {
                    return false
                }
                return true
            }
            let summary = switch count {
            case 0: String(localized: "No Results")
            case 1: String(localized: "1 result")
            default: String(localized: "\(count) results")
            }
            UIAccessibility.post(notification: .announcement, argument: summary)
        }
    }

    // MARK: - Position

    /// The lists end above the keyboard, or else clear of the bottom edge
    /// effect, like the other lists of the app.
    private func updateContentInsets() {
        let keyboardHeight = max(0, keyboardSpacer.frame.height - view.safeAreaInsets.bottom)
        var bottom = keyboardHeight
        if #available(iOS 26.0, *) {
            bottom = max(bottom, UIScrollView.softEdgeClearance(
                safeAreaBottom: view.safeAreaInsets.bottom,
                isInTabBarController: tabBarController != nil,
            ))
        }
        setInsets(of: resultsTableView, top: scopeBar.bounds.height, bottom: bottom)
        setInsets(of: historyTableView, top: 0, bottom: bottom)
        setInsets(of: messageView, top: presented.query == nil ? 0 : scopeBar.bounds.height, bottom: keyboardHeight)
    }

    private func setInsets(of scrollView: UIScrollView, top: CGFloat, bottom: CGFloat) {
        let insets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        guard scrollView.contentInset != insets else { return }
        let wasAtTop = scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 1
        scrollView.contentInset = insets
        scrollView.verticalScrollIndicatorInsets = insets
        if wasAtTop {
            scrollToTop(scrollView)
        }
    }

    private func scrollToTop(_ scrollView: UIScrollView) {
        scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.adjustedContentInset.top), animated: false)
    }

    func recordScrollAnchor() {
        guard content == .results,
              resultsTableView.contentOffset.y > -resultsTableView.adjustedContentInset.top + 1
        else {
            session.scrollAnchor = nil
            return
        }
        let visibleTop = resultsTableView.contentOffset.y + resultsTableView.adjustedContentInset.top
        let firstRow = resultsTableView.indexPathsForVisibleRows?.first { indexPath in
            resultsTableView.rectForRow(at: indexPath).midY > visibleTop
        }
        guard let firstRow, case let .row(id) = resultsDataSource.itemIdentifier(for: firstRow) else { return }
        session.scrollAnchor = id
    }

    private func restoreScrollAnchorIfNeeded() {
        guard restoresScrollAnchor else { return }
        restoresScrollAnchor = false
        guard content == .results else { return }
        guard let anchor = session.scrollAnchor,
              let indexPath = resultsDataSource.indexPath(for: .row(anchor))
        else {
            scrollToTop(resultsTableView)
            return
        }
        resultsTableView.scrollToRow(at: indexPath, at: .top, animated: false)
    }
}

// MARK: - Search field

extension SearchViewController: UISearchControllerDelegate {
    func willPresentSearchController(_: UISearchController) {
        isPresentingSearch = true
    }

    func didPresentSearchController(_: UISearchController) {
        isPresentingSearch = false
        Task { @MainActor [weak self] in self?.refusesFocus = false }
    }

    func willDismissSearchController(_: UISearchController) {
        isPresentingSearch = false
        refusesFocus = false
    }
}

extension SearchViewController: UISearchResultsUpdating, UISearchBarDelegate {
    func updateSearchResults(for searchController: UISearchController) {
        // A layout that is being replaced may still report its empty field.
        guard viewIfLoaded?.window != nil else { return }
        let searchBar = searchController.searchBar
        session.updateText(
            searchBar.text ?? "",
            isComposing: searchBar.searchTextField.markedTextRange != nil,
        )
    }

    func searchBarShouldBeginEditing(_: UISearchBar) -> Bool {
        !refusesFocus
    }

    func searchBarSearchButtonClicked(_: UISearchBar) {
        session.commit()
        dismissKeyboard()
    }
}
