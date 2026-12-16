//
//  LibraryListViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import SnapKit
import Then
import UIKit

nonisolated enum LibraryListSection: Hashable {
    case items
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
        var menuAccessibilityLabel: String?
        var observesLibraryNotifications = false
        var observesCleanSongTitle = false
    }

    let environment: AppEnvironment
    let tableView = UITableView(frame: UIScreen.main.bounds, style: .plain)
    var dataSource: LibraryListDiffableDataSource!
    var cancellables: Set<AnyCancellable> = []

    private let configuration: Configuration
    private var hasAppliedInitialSnapshot = false
    private var hasPreparedInitialData = false
    private let emptyStateView: EmptyStateView

    lazy var menus = MediaMenuDependencies(environment: environment, viewController: self)
    lazy var finishSelectionButton = UIBarButtonItem(
        image: UIImage(systemName: "checkmark.circle"),
        primaryAction: UIAction { [weak self] _ in
            self?.setEditing(false, animated: true)
        },
    )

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
            dataSource.itemIdentifier(for: indexPath)?.identifier
        }
    }

    func applyListSnapshot(
        items: [LibraryListItem],
        reconfiguring: [LibraryListItem] = [],
        reconfigureExisting: Bool = false,
        animatingDifferences: Bool? = nil,
    ) {
        var snapshot = NSDiffableDataSourceSnapshot<LibraryListSection, LibraryListItem>()
        snapshot.appendSections([.items])
        snapshot.appendItems(items, toSection: .items)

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
        hasAppliedInitialSnapshot = true
        emptyStateView.isHidden = !items.isEmpty
    }

    func reconfigureItemsMatching(_ predicate: (LibraryListItem) -> Bool) {
        var snapshot = dataSource.snapshot()
        let itemsToReconfigure = snapshot.itemIdentifiers.filter(predicate)
        guard !itemsToReconfigure.isEmpty else { return }
        snapshot.reconfigureItems(itemsToReconfigure)
        dataSource.apply(snapshot, animatingDifferences: hasAppliedInitialSnapshot && view.window != nil)
    }

    // MARK: - Subclass Hooks

    func configureTableCells() {}

    func dequeueCell(for _: UITableView, at _: IndexPath, item _: LibraryListItem) -> UITableViewCell {
        UITableViewCell()
    }

    func reloadContent(animatingDifferences _: Bool?) {}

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

    // MARK: - UITableViewDelegate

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
        dataSource.itemIdentifier(for: indexPath) != nil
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
        tableView.applySoftEdgeEffects()
        view.addSubview(tableView)
        tableView.snp.makeConstraints { $0.edges.equalToSuperview() }

        view.addSubview(emptyStateView)
        emptyStateView.snp.makeConstraints { $0.center.equalTo(view.safeAreaLayoutGuide) }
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
