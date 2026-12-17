//
//  LibraryListViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import MuseAmpDatabaseKit
import SnapKit
import UIKit

nonisolated enum LibraryListSection: Hashable {
    case items
    /// The rows under one letter of the index.
    case letter(String)
}

nonisolated enum LibraryListItem: Hashable {
    case primary(String)

    var identifier: String {
        switch self {
        case let .primary(id): id
        }
    }
}

final class LibraryListDiffableDataSource: UITableViewDiffableDataSource<LibraryListSection, LibraryListItem> {
    /// The letters beside the list, one per section; empty without an index.
    fileprivate(set) var letters: [String] = []

    override func sectionIndexTitles(for _: UITableView) -> [String]? {
        letters.isEmpty ? nil : letters
    }

    override func tableView(_: UITableView, sectionForSectionIndexTitle _: String, at index: Int) -> Int {
        index
    }

    /// Every list's rows can be selected together (Select mode); swipes
    /// come from the controller.
    override func tableView(_: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        itemIdentifier(for: indexPath) != nil
    }
}

@MainActor
class LibraryListViewController: UIViewController, UITableViewDelegate {
    struct Configuration {
        let emptyIcon: String
        let emptyTitle: String
        let emptySubtitle: String
        let estimatedRowHeight: CGFloat
        /// Where the list's menus show.
        let menuPlace: MenuPlace
        /// The page its "…" and Select mode are about.
        let menuPage: MenuPage
        var observesLibraryNotifications = false
        var observesCleanSongTitle = false
    }

    let environment: AppEnvironment
    let tableView = NonFloatingHeaderTableView(frame: UIScreen.main.bounds, style: .plain)
    var dataSource: LibraryListDiffableDataSource!
    var cancellables: Set<AnyCancellable> = []

    private let configuration: Configuration
    private var hasAppliedInitialSnapshot = false
    private var hasPreparedInitialData = false
    private let emptyStateView: EmptyStateView
    /// The newest list update that came while a long-press menu was open,
    /// and the rows to redraw then. Applied once the menu has gone, so the
    /// menu's row never moves under it (plan §8.1).
    private var heldListUpdate: (() -> Void)?
    private var heldReconfigures: Set<LibraryListItem> = []

    lazy var menus = MenuHost(environment: environment, viewController: self, place: configuration.menuPlace)
    /// The page's "…", and Select mode's Done and "…": made once by the
    /// host, never replaced, so an open menu stays open (plan §8.2).
    private lazy var pageButton = menus.pageButton(configuration.menuPage)
    private lazy var selectionButton = menus.selectionButton(configuration.menuPage) { [weak self] in
        self?.currentSelection()
    }

    private lazy var doneButton = menus.doneButton(configuration.menuPage)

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
        menus.pageHandler = self
        // In Select mode a selected row's VoiceOver actions are the
        // selection's; an unselected row has none.
        menus.selectionForRow = { [weak self] view in
            guard let self, let cell = view as? UITableViewCell,
                  let indexPath = tableView.indexPath(for: cell),
                  tableView.indexPathsForSelectedRows?.contains(indexPath) == true
            else { return nil }
            return currentSelection()
        }
        updateNavigationItems()
        configureObservers()

        hasPreparedInitialData = true
        reloadContent(animatingDifferences: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard hasPreparedInitialData else { return }
        reloadContent(animatingDifferences: false)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        tableView.updateSoftEdgeClearance(in: self)
    }

    // A menu open when the screen goes or changes size may never report its
    // end: held updates go through now (L4).
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        menus.releaseContextMenuHold()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        menus.releaseContextMenuHold()
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        tableView.setEditing(editing, animated: animated)
        menus.place.isSelecting = editing
        updateNavigationItems()
        menus.selectionDidChange()
    }

    /// The leading item outside Select mode, such as the Settings gear of
    /// the tab layout. Select mode puts its Done there instead.
    var leadingRootItem: UIBarButtonItem? {
        didSet {
            guard !isEditing else { return }
            navigationItem.leftBarButtonItem = leadingRootItem
        }
    }

    /// One item on each side (plan §5): the gear and "More", or Done and
    /// "Selection Actions". The items are the same ones each time, and set
    /// only when they change.
    func updateNavigationItems() {
        let leading = isEditing ? doneButton : leadingRootItem
        let trailing = isEditing ? selectionButton : pageButton
        if navigationItem.leftBarButtonItem !== leading {
            navigationItem.leftBarButtonItem = leading
        }
        if navigationItem.rightBarButtonItems?.count != 1 || navigationItem.rightBarButtonItem !== trailing {
            navigationItem.rightBarButtonItems = [trailing]
        }
    }

    /// The selected rows' IDs, in list order.
    func selectedPrimaryIdentifiers() -> [String] {
        guard let selectedRows = tableView.indexPathsForSelectedRows else { return [] }
        return selectedRows.sorted().compactMap { indexPath in
            dataSource.itemIdentifier(for: indexPath)?.identifier
        }
    }

    /// What Select mode's menu is about, read when it opens.
    func currentSelection() -> MenuSelection? {
        guard isEditing else { return nil }
        return menuSelection(for: selectedPrimaryIdentifiers())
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
        items: [LibraryListItem],
        letterSections: [LibraryIndexSection] = [],
        isNewOrder: Bool = false,
        reconfiguring: [LibraryListItem] = [],
        reconfigureExisting: Bool = false,
        animatingDifferences: Bool? = nil,
    ) {
        if menus.isShowingContextMenu {
            holdUntilMenuCloses { [weak self] in
                self?.applyListSnapshot(
                    items: items,
                    letterSections: letterSections,
                    isNewOrder: isNewOrder,
                    reconfiguring: reconfiguring,
                    reconfigureExisting: reconfigureExisting,
                    animatingDifferences: animatingDifferences,
                )
            }
            menus.dismissContextMenu(in: tableView) { items.contains(.primary($0)) }
            return
        }
        var snapshot = NSDiffableDataSourceSnapshot<LibraryListSection, LibraryListItem>()
        let letterSections = LibraryLetterIndex.visibleSections(letterSections, rowCount: items.count)
        if letterSections.isEmpty {
            snapshot.appendSections([.items])
            snapshot.appendItems(items, toSection: .items)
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
            emptyStateView.isHidden = !items.isEmpty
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
        emptyStateView.isHidden = !items.isEmpty
    }

    private func replaceRows(
        with snapshot: NSDiffableDataSourceSnapshot<LibraryListSection, LibraryListItem>,
        scrollsToTop: Bool,
    ) {
        // A reload clears the table's selection; Select mode keeps what was
        // chosen and still listed (review-p4 M4).
        let selected = isEditing
            ? (tableView.indexPathsForSelectedRows ?? []).compactMap(dataSource.itemIdentifier(for:))
            : []
        let replace = { [self] in
            dataSource.applySnapshotUsingReloadData(snapshot)
            if isEditing {
                for item in selected {
                    guard let indexPath = dataSource.indexPath(for: item) else { continue }
                    tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
                }
                menus.selectionDidChange()
            }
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
        if menus.isShowingContextMenu {
            heldReconfigures.formUnion(itemsToReconfigure)
            holdUntilMenuCloses(nil)
            return
        }
        snapshot.reconfigureItems(itemsToReconfigure)
        dataSource.apply(snapshot, animatingDifferences: hasAppliedInitialSnapshot && view.window != nil)
    }

    /// Keeps `update` (the newest replaces an older one: each is the whole
    /// list) until the open menu has gone, then applies it and redraws the
    /// held rows.
    private func holdUntilMenuCloses(_ update: (() -> Void)?) {
        let isHolding = heldListUpdate != nil || !heldReconfigures.isEmpty
        if let update {
            heldListUpdate = update
        }
        guard !isHolding else { return }
        menus.afterContextMenuCloses { [weak self] in
            self?.applyHeldUpdates()
        }
    }

    private func applyHeldUpdates() {
        let update = heldListUpdate
        let reconfigures = heldReconfigures
        heldListUpdate = nil
        heldReconfigures = []
        update?()
        guard !reconfigures.isEmpty else { return }
        reconfigureItemsMatching { reconfigures.contains($0) }
    }

    // MARK: - Subclass Hooks

    func configureTableCells() {}

    func dequeueCell(for _: UITableView, at _: IndexPath, item _: LibraryListItem) -> UITableViewCell {
        UITableViewCell()
    }

    func reloadContent(animatingDifferences _: Bool?) {}

    /// The rows as a selection of their kind; empty IDs give an empty one.
    func menuSelection(for _: [String]) -> MenuSelection? {
        nil
    }

    /// The orders Sort By offers, and the one in use.
    var menuSortOptions: [MenuSortOption] {
        []
    }

    var menuSortOptionID: String? {
        nil
    }

    func applySortOption(id _: String) {}

    /// Every row's songs, in order, for Play and Shuffle in the "…".
    func listSongs() async -> [SongRef] {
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

    /// What a drag of the row carries (`+Drag`); nil rows are not dragged.
    func dragSubject(for _: LibraryListItem) -> MenuSubject? {
        nil
    }

    /// What a drop on the row, or on the list itself (nil), lands on.
    func dropTarget(for _: LibraryListItem?) -> MenuDropTarget {
        .library
    }

    /// Whether hovering a drag over the row opens it.
    func springLoadsRow(_: LibraryListItem) -> Bool {
        false
    }

    func libraryDidSync() {}

    func artworkDidUpdate(trackIDs _: Set<String>) {}

    func playHistoryDidChange() {}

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
            menus.selectionDidChange()
            return
        }
        tableView.deselectRow(at: indexPath, animated: true)
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        didSelectItem(item)
    }

    func tableView(_: UITableView, didDeselectRowAt _: IndexPath) {
        if isEditing {
            menus.selectionDidChange()
        }
    }

    func tableView(_: UITableView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        menus.beginsSelectionOnTwoFingerPan(overRow: dataSource.itemIdentifier(for: indexPath) != nil)
    }

    func tableView(_: UITableView, didBeginMultipleSelectionInteractionAt _: IndexPath) {
        menus.twoFingerPanDidBegin()
    }

    func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard !isEditing, let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return trailingSwipeActions(for: item) ?? MenuHost.noSwipe
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
        guard isEditing else {
            return contextMenuConfiguration(for: item, at: indexPath)
        }
        // Select mode: a selected row shows the selection's menu, an
        // unselected one nothing (plan §8.1).
        guard tableView.indexPathsForSelectedRows?.contains(indexPath) == true,
              let selection = currentSelection()
        else { return nil }
        return menus.selectionContextMenu(selection, rowKey: item.identifier)
    }

    func tableView(
        _: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        menuPreview(for: configuration)
    }

    func tableView(
        _: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        menuPreview(for: configuration)
    }

    func tableView(
        _: UITableView,
        willDisplayContextMenu configuration: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        menus.contextMenuWillDisplay(configuration)
    }

    func tableView(
        _: UITableView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?,
    ) {
        menus.contextMenuWillEnd(animator: animator)
    }

    /// A menu from the host names its row by the row's item ID, so the
    /// preview finds the row where it is now.
    private func menuPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        menus.preview(for: configuration, in: tableView) { [weak self] itemID in
            itemID.rowKey.flatMap { self?.dataSource.indexPath(for: .primary($0)) }
        }
    }

    func tableView(
        _: UITableView,
        willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
        animator: any UIContextMenuInteractionCommitAnimating,
    ) {
        // A selection's menu opens nothing.
        guard !isEditing else { return }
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
        configureDragAndDrop()
        view.addSubview(tableView)
        tableView.snp.makeConstraints { $0.edges.equalToSuperview() }

        view.addSubview(emptyStateView)
        emptyStateView.snp.makeConstraints { make in
            make.center.equalTo(view.safeAreaLayoutGuide)
            // A long subtitle wraps inside the margins instead of running off the sides.
            make.leading.greaterThanOrEqualTo(view.safeAreaLayoutGuide).inset(InterfaceStyle.Spacing.large)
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

// MARK: - The page's "…" and Select mode

extension LibraryListViewController: MenuPageHandling {
    var menuPageFact: MenuPageFact {
        MenuPageFact(
            itemCount: dataSource.snapshot().numberOfItems,
            sortOptions: menuSortOptions,
            sortOptionID: menuSortOptionID,
        )
    }

    func menuPageSongs() async -> [SongRef] {
        await listSongs()
    }

    func performPageCommand(_ command: MenuPageCommand) {
        switch command {
        case .select:
            setEditing(true, animated: true)
        case .selectAll:
            if !isEditing {
                setEditing(true, animated: true)
            }
            let snapshot = dataSource.snapshot()
            for item in snapshot.itemIdentifiers {
                guard let indexPath = dataSource.indexPath(for: item) else { continue }
                tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
            }
            menus.selectionDidChange()
        case .endSelecting:
            guard isEditing else { return }
            setEditing(false, animated: true)
        case let .sort(id):
            applySortOption(id: id)
        case .toggleReorder, .showCover, .changeCover, .regenerateCover:
            break
        }
    }
}

/// Edit › Select All (⌘A) and Delete (⌫) in Select mode: the menu bar plans
/// `currentSelection()` with `menus`, as the selection "…" does.
extension LibraryListViewController: MenuSelectionCommandTarget {}
