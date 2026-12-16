//
//  LibraryListViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import MuseAmpDatabaseKit
import SnapKit
import Then
import UIKit

nonisolated enum LibraryListSection: Hashable {
    case items
    case searchResults
    /// The rows under one letter of the index.
    case letter(String)
}

nonisolated enum LibraryListItem: Hashable {
    case primary(String)
    case searchResult(String)

    var identifier: String {
        switch self {
        case let .primary(id), let .searchResult(id):
            id
        }
    }

    var isPrimary: Bool {
        if case .primary = self {
            return true
        }
        return false
    }
}

final class LibraryListDiffableDataSource: UITableViewDiffableDataSource<LibraryListSection, LibraryListItem> {
    var canEditRowHandler: ((IndexPath, LibraryListItem) -> Bool)?
    /// The letters beside the list, one per section; empty without an index.
    fileprivate(set) var letters: [String] = []

    override func sectionIndexTitles(for _: UITableView) -> [String]? {
        letters.isEmpty ? nil : letters
    }

    override func tableView(_: UITableView, sectionForSectionIndexTitle _: String, at index: Int) -> Int {
        index
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        guard let canEditRowHandler else {
            return super.tableView(tableView, canEditRowAt: indexPath)
        }
        guard let item = itemIdentifier(for: indexPath) else { return false }
        return canEditRowHandler(indexPath, item)
    }
}

@MainActor
class LibraryListViewController: UIViewController, UITableViewDelegate, UISearchResultsUpdating {
    struct Configuration {
        let emptyIcon: String
        let emptyTitle: String
        let emptySubtitle: String
        let searchPlaceholder: String
        let estimatedRowHeight: CGFloat
        var menuAccessibilityLabel: String?
        var observesLibraryNotifications = false
        var observesCleanSongTitle = false
    }

    let environment: AppEnvironment
    let tableView = UITableView(frame: UIScreen.main.bounds, style: .plain)
    var dataSource: LibraryListDiffableDataSource!
    var cancellables: Set<AnyCancellable> = []
    var currentQuery = ""
    var debounceTask: Task<Void, Never>?
    var searchTask: Task<Void, Never>?

    private let configuration: Configuration
    private var hasAppliedInitialSnapshot = false
    private var hasPreparedInitialData = false
    private let emptyStateView: EmptyStateView
    private let noResultsView = EmptyStateView(
        icon: "magnifyingglass",
        title: String(localized: "No Results"),
        subtitle: String(localized: "Try a different search term"),
    ).then { $0.isHidden = true }

    lazy var menus = MediaMenuDependencies(environment: environment, viewController: self)
    lazy var searchController = UISearchController(searchResultsController: nil).then {
        $0.searchResultsUpdater = self
        $0.obscuresBackgroundDuringPresentation = false
        $0.searchBar.placeholder = configuration.searchPlaceholder
    }

    lazy var finishSelectionButton = UIBarButtonItem(
        image: UIImage(systemName: "checkmark.circle"),
        primaryAction: UIAction { [weak self] _ in
            self?.setEditing(false, animated: true)
        },
    )

    var isSearchActive: Bool {
        searchController.isActive && !(searchController.searchBar.text?.isEmpty ?? true)
    }

    init(environment: AppEnvironment, configuration: Configuration) {
        self.environment = environment
        self.configuration = configuration
        emptyStateView = EmptyStateView(
            icon: configuration.emptyIcon,
            title: configuration.emptyTitle,
            subtitle: configuration.emptySubtitle,
        )
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    deinit {
        debounceTask?.cancel()
        searchTask?.cancel()
        NotificationCenter.default.removeObserver(self, name: .libraryDidSync, object: nil)
        NotificationCenter.default.removeObserver(self, name: .artworkDidUpdate, object: nil)
        NotificationCenter.default.removeObserver(self, name: .playHistoryDidChange, object: nil)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        configureBaseTableView()
        configureTableCells()
        configureDataSource()
        configureNavBar()
        configureObservers()

        hasPreparedInitialData = true
        reloadContent(animatingDifferences: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard hasPreparedInitialData else { return }
        reloadContent(animatingDifferences: false)
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        tableView.setEditing(editing, animated: animated)
        updateNavigationItems()
    }

    func updateNavigationItems() {
        if isEditing {
            navigationItem.leftBarButtonItem = finishSelectionButton
            navigationItem.rightBarButtonItems = [
                UIBarButtonItem(
                    image: UIImage(systemName: "ellipsis.circle"),
                    menu: makeEditingMenu(),
                ),
            ]
            return
        }

        navigationItem.leftBarButtonItem = nil
        let menuButton = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: makePrimaryMenu(),
        ).then {
            $0.accessibilityLabel = configuration.menuAccessibilityLabel
        }
        navigationItem.rightBarButtonItems = [menuButton] + trailingNavigationBarButtons()
    }

    func makeSelectAction() -> UIAction {
        UIAction(
            title: String(localized: "Select"),
            image: UIImage(systemName: "checkmark.circle"),
        ) { [weak self] _ in
            self?.setEditing(true, animated: true)
        }
    }

    func selectedPrimaryIdentifiers() -> [String] {
        guard let selectedRows = tableView.indexPathsForSelectedRows else { return [] }
        return selectedRows.compactMap { indexPath in
            guard let item = dataSource.itemIdentifier(for: indexPath),
                  case let .primary(id) = item
            else { return nil }
            return id
        }
    }

    /// True while the rows are grouped under letters, with the index beside
    /// them. Rows then hide their chevron, which the index would cover.
    var showsLetterIndex: Bool {
        !dataSource.letters.isEmpty
    }

    /// `letterSections` groups the rows under letters and shows the index,
    /// when the list is long enough (`LibraryLetterIndex`). Pass
    /// `isNewOrder` after a sort change: the rows are replaced in one
    /// cross-dissolve and the list starts at the top, instead of every row
    /// moving to its new place.
    func applyListSnapshot(
        section: LibraryListSection,
        items: [LibraryListItem],
        letterSections: [LibraryIndexSection] = [],
        isNewOrder: Bool = false,
        reconfiguring: [LibraryListItem] = [],
        reconfigureExisting: Bool = false,
        animatingDifferences: Bool? = nil,
    ) {
        var snapshot = NSDiffableDataSourceSnapshot<LibraryListSection, LibraryListItem>()
        let letterSections = LibraryLetterIndex.visibleSections(letterSections, rowCount: items.count)
        if letterSections.isEmpty {
            snapshot.appendSections([section])
            snapshot.appendItems(items, toSection: section)
        }
        for letterSection in letterSections {
            snapshot.appendSections([.letter(letterSection.letter)])
            snapshot.appendItems(Array(items[letterSection.range]), toSection: .letter(letterSection.letter))
        }
        let togglesLetterIndex = dataSource.letters.isEmpty != letterSections.isEmpty
        let lettersChanged = dataSource.letters != letterSections.map(\.letter)
        dataSource.letters = letterSections.map(\.letter)

        if hasAppliedInitialSnapshot, isNewOrder || togglesLetterIndex {
            replaceRows(with: snapshot, scrollsToTop: isNewOrder)
            updateEmptyState(isSearch: section == .searchResults, isEmpty: items.isEmpty)
            return
        }

        if reconfigureExisting {
            let previousItems = Set(dataSource.snapshot().itemIdentifiers)
            let toReconfigure = items.filter { previousItems.contains($0) }
            if !toReconfigure.isEmpty {
                snapshot.reconfigureItems(toReconfigure)
            }
        } else if !reconfiguring.isEmpty {
            snapshot.reconfigureItems(reconfiguring)
        }

        let animate = hasAppliedInitialSnapshot && (animatingDifferences ?? (view.window != nil))
        dataSource.apply(snapshot, animatingDifferences: animate)
        if lettersChanged {
            tableView.reloadSectionIndexTitles()
        }
        hasAppliedInitialSnapshot = true
        updateEmptyState(isSearch: section == .searchResults, isEmpty: items.isEmpty)
    }

    private func replaceRows(
        with snapshot: NSDiffableDataSourceSnapshot<LibraryListSection, LibraryListItem>,
        scrollsToTop: Bool,
    ) {
        let replace = { [self] in
            dataSource.applySnapshotUsingReloadData(snapshot)
            guard scrollsToTop else { return }
            tableView.layoutIfNeeded()
            tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
        }
        guard view.window != nil else {
            replace()
            return
        }
        Interface.transition(with: tableView, duration: 0.25, animations: replace)
    }

    func reconfigureItemsMatching(_ predicate: (LibraryListItem) -> Bool) {
        var snapshot = dataSource.snapshot()
        let itemsToReconfigure = snapshot.itemIdentifiers.filter(predicate)
        guard !itemsToReconfigure.isEmpty else { return }
        snapshot.reconfigureItems(itemsToReconfigure)
        dataSource.apply(snapshot, animatingDifferences: hasAppliedInitialSnapshot && view.window != nil)
    }

    func scheduleSearch<Result: Sendable>(
        query: String,
        debounce: Bool,
        perform: @escaping @Sendable () async -> Result?,
        apply: @escaping @MainActor (Result) -> Void,
    ) {
        debounceTask?.cancel()
        searchTask?.cancel()

        let startSearch = { [weak self] in
            guard let self else { return }
            searchTask = Task { [weak self] in
                let result: Result? = await Task.detached(priority: .userInitiated) {
                    await perform()
                }.value
                guard !Task.isCancelled, let result else { return }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, currentQuery == query else { return }
                    apply(result)
                }
            }
        }

        guard debounce else {
            startSearch()
            return
        }

        debounceTask = Task {
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            startSearch()
        }
    }

    func cancelSearchTasks() {
        debounceTask?.cancel()
        debounceTask = nil
        searchTask?.cancel()
        searchTask = nil
    }

    // MARK: - Subclass Hooks

    func configureTableCells() {}

    func canEditRow(at _: IndexPath, item _: LibraryListItem) -> Bool? {
        nil
    }

    func dequeueCell(for _: UITableView, at _: IndexPath, item _: LibraryListItem) -> UITableViewCell {
        UITableViewCell()
    }

    func reloadContent(animatingDifferences _: Bool?) {}

    func handleSearchQueryChange(_ _: String, debounce _: Bool, animatingDifferences _: Bool?) {}

    func makePrimaryMenu() -> UIMenu {
        UIMenu()
    }

    func makeEditingMenu() -> UIMenu {
        UIMenu()
    }

    func trailingNavigationBarButtons() -> [UIBarButtonItem] {
        []
    }

    func didSelectItem(_ _: LibraryListItem) {}

    func trailingSwipeActions(for _: LibraryListItem) -> UISwipeActionsConfiguration? {
        nil
    }

    func contextMenuConfiguration(for _: LibraryListItem, at _: IndexPath) -> UIContextMenuConfiguration? {
        nil
    }

    func willPerformPreviewAction(for _: UIContextMenuConfiguration, animator _: any UIContextMenuInteractionCommitAnimating) {}

    func libraryDidSync() {}

    func artworkDidUpdate(trackIDs _: Set<String>) {}

    func playHistoryDidChange() {}

    // MARK: - UISearchResultsUpdating

    func updateSearchResults(for searchController: UISearchController) {
        let query = searchController.searchBar.text ?? ""
        currentQuery = query
        handleSearchQueryChange(query, debounce: true, animatingDifferences: nil)
    }

    // MARK: - UITableViewDelegate

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard dataSource.letters.indices.contains(section),
              let header = tableView.dequeueReusableHeaderFooterView(
                  withIdentifier: LibraryLetterHeaderView.reuseID,
              ) as? LibraryLetterHeaderView
        else { return nil }
        header.configure(letter: dataSource.letters[section])
        return header
    }

    func tableView(_: UITableView, heightForHeaderInSection _: Int) -> CGFloat {
        showsLetterIndex ? UITableView.automaticDimension : 0
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if isEditing {
            updateNavigationItems()
            return
        }
        tableView.deselectRow(at: indexPath, animated: true)
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        didSelectItem(item)
    }

    func tableView(_: UITableView, didDeselectRowAt _: IndexPath) {
        guard isEditing else { return }
        updateNavigationItems()
    }

    func tableView(_: UITableView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        !isSearchActive && dataSource.itemIdentifier(for: indexPath) != nil
    }

    func tableView(_: UITableView, didBeginMultipleSelectionInteractionAt _: IndexPath) {
        setEditing(true, animated: true)
    }

    func tableViewDidEndMultipleSelectionInteraction(_: UITableView) {
        updateNavigationItems()
    }

    func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return trailingSwipeActions(for: item)
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard !isEditing, let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return contextMenuConfiguration(for: item, at: indexPath)
    }

    func tableView(
        _: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        CellContextMenuPreviewHelper.targetedPreview(for: configuration, in: tableView)
    }

    func tableView(
        _: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        CellContextMenuPreviewHelper.targetedPreview(for: configuration, in: tableView)
    }

    func tableView(
        _: UITableView,
        willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
        animator: any UIContextMenuInteractionCommitAnimating,
    ) {
        willPerformPreviewAction(for: configuration, animator: animator)
    }

    // MARK: - Private Setup

    private func configureBaseTableView() {
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = configuration.estimatedRowHeight
        tableView.separatorStyle = .none
        tableView.allowsMultipleSelectionDuringEditing = true
        tableView.sectionHeaderTopPadding = 0
        tableView.register(
            LibraryLetterHeaderView.self,
            forHeaderFooterViewReuseIdentifier: LibraryLetterHeaderView.reuseID,
        )
        tableView.applySoftEdgeEffects()
        view.addSubview(tableView)
        tableView.snp.makeConstraints { $0.edges.equalToSuperview() }

        for stateView in [emptyStateView, noResultsView] {
            view.addSubview(stateView)
            stateView.snp.makeConstraints { $0.center.equalTo(view.safeAreaLayoutGuide) }
        }
        // Lists that load off the main thread must not flash "No Songs Yet"
        // before their first snapshot; `applyListSnapshot` reveals it.
        emptyStateView.isHidden = true
    }

    private func configureDataSource() {
        dataSource = LibraryListDiffableDataSource(tableView: tableView) { [weak self] tableView, indexPath, item in
            guard let self else { return UITableViewCell() }
            return dequeueCell(for: tableView, at: indexPath, item: item)
        }
        dataSource.defaultRowAnimation = .fade
        dataSource.canEditRowHandler = { [weak self] indexPath, item in
            guard let self else { return false }
            return canEditRow(at: indexPath, item: item) ?? true
        }
    }

    private func configureNavBar() {
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        updateNavigationItems()
    }

    private func configureObservers() {
        if configuration.observesLibraryNotifications {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleLibraryDidSyncNotification),
                name: .libraryDidSync,
                object: nil,
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleArtworkDidUpdateNotification(_:)),
                name: .artworkDidUpdate,
                object: nil,
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handlePlayHistoryDidChangeNotification),
                name: .playHistoryDidChange,
                object: nil,
            )
        }
        if configuration.observesCleanSongTitle {
            LibraryUI.observeCleanSongTitle(in: &cancellables) { [weak self] in
                LibraryUI.reconfigureAllItems(in: self?.dataSource)
            }
        }
    }

    private func updateEmptyState(isSearch: Bool, isEmpty: Bool) {
        emptyStateView.isHidden = isSearch || !isEmpty
        noResultsView.isHidden = !isSearch || !isEmpty
    }

    @objc private func handleLibraryDidSyncNotification() {
        libraryDidSync()
    }

    @objc private func handlePlayHistoryDidChangeNotification() {
        playHistoryDidChange()
    }

    @objc private func handleArtworkDidUpdateNotification(_ notification: Notification) {
        guard let trackIDs = notification.userInfo?[AppNotificationUserInfoKey.trackIDs] as? [String],
              !trackIDs.isEmpty
        else { return }
        artworkDidUpdate(trackIDs: Set(trackIDs))
    }
}
