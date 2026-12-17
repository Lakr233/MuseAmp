//
//  DownloadsViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import ConfigurableKit
import MuseAmpDatabaseKit
import SnapKit
import UIKit

private nonisolated enum DownloadsSection: Int, Hashable {
    case tasks
}

private final class DownloadsDiffableDataSource: UITableViewDiffableDataSource<DownloadsSection, String> {
    override func tableView(_: UITableView, canEditRowAt _: IndexPath) -> Bool {
        true
    }
}

final class DownloadsViewController: UIViewController {
    private let environment: AppEnvironment
    private let tableView = UITableView(frame: UIScreen.main.bounds, style: .plain)
    private let emptyStateView = EmptyStateView(
        icon: "arrow.down.circle",
        title: String(localized: "No Active Downloads"),
        subtitle: String(localized: "Downloads will appear here"),
    )

    private var cancellables: Set<AnyCancellable> = []
    private var currentTasks: [ActiveDownloadTask] = []
    private var tasksByTrackID: [String: ActiveDownloadTask] = [:]
    private var hasAppliedInitialSnapshot = false
    private var isShowingRowContextMenu = false
    private var hasPendingUIRefresh = false
    private lazy var diffableDataSource = makeDataSource()
    private lazy var menus = MenuHost(
        environment: environment,
        viewController: self,
        place: MenuPlace(.downloads),
        includesExport: false,
    )

    private var downloadManager: DownloadManager {
        environment.downloadManager
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Downloads")
        view.backgroundColor = .systemBackground

        configureTableView()
        configureEmptyState()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis"),
            menu: makeBarButtonMenu(),
        )
        bindToManager()

        LibraryUI.observeCleanSongTitle(in: &cancellables) { [weak self] in
            LibraryUI.reconfigureAllItems(in: self?.diffableDataSource)
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        tableView.updateSoftEdgeClearance(in: self)
    }
}

private extension DownloadsViewController {
    func configureTableView() {
        tableView.delegate = self
        tableView.rowHeight = 60
        tableView.separatorStyle = .none
        tableView.applySoftEdgeEffects()
        tableView.register(DownloadProgressCell.self, forCellReuseIdentifier: DownloadProgressCell.reuseID)
        view.addSubview(tableView)
        tableView.snp.makeConstraints { $0.edges.equalToSuperview() }
        _ = diffableDataSource
    }

    func configureEmptyState() {
        view.addSubview(emptyStateView)
        emptyStateView.snp.makeConstraints { make in
            make.center.equalTo(view.safeAreaLayoutGuide)
            make.leading.greaterThanOrEqualTo(view.safeAreaLayoutGuide).inset(InterfaceStyle.Spacing.large)
        }
    }

    func makeBarButtonMenu() -> UIMenu {
        UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.buildMenuElements() ?? [])
            },
        ])
    }

    func buildMenuElements() -> [UIMenuElement] {
        var groups: [[UIMenuElement]] = []
        groups.append([makeConcurrentDownloadsMenu()])

        let hasActiveTasks = currentTasks.contains { $0.state != .failed }
        if hasActiveTasks {
            let paused = downloadManager.isPausedAll
            let toggleAction = if paused {
                UIAction(
                    title: String(localized: "Resume All"),
                    image: UIImage(systemName: "play"),
                ) { [weak self] _ in
                    self?.downloadManager.resumeAll()
                }
            } else {
                UIAction(
                    title: String(localized: "Pause All"),
                    image: UIImage(systemName: "pause"),
                ) { [weak self] _ in
                    self?.downloadManager.pauseAll()
                }
            }
            groups.append([toggleAction])
        }

        let hasWaitingForNetwork = currentTasks.contains { $0.state == .waitingForNetwork }
        if hasWaitingForNetwork, downloadManager.isPausedForNetwork {
            let cellularAction = UIAction(
                title: String(localized: "Download Now (Use Cellular)"),
                image: UIImage(systemName: "antenna.radiowaves.left.and.right"),
            ) { [weak self] _ in
                guard let self else { return }
                for task in currentTasks where task.state == .waitingForNetwork {
                    downloadManager.allowCellularDownload(trackID: task.trackID)
                }
            }
            groups.append([cellularAction])
        }

        if !currentTasks.isEmpty {
            let clearAction = UIAction(
                title: String(localized: "Clear Download List"),
                image: UIImage(systemName: "trash"),
                attributes: .destructive,
            ) { [weak self] _ in
                self?.downloadManager.cancelAllTasks()
            }
            groups.append([clearAction])
        }

        return groups.map { UIMenu(options: .displayInline, children: $0) }
    }

    func makeConcurrentDownloadsMenu() -> UIMenu {
        let currentValue = AppPreferences.maxConcurrentDownloads
        let actions = (1 ... 8).map { count in
            UIAction(
                title: "\(count)",
                state: currentValue == count ? .on : .off,
            ) { _ in
                ConfigurableKit.set(value: count, forKey: AppPreferences.maxConcurrentDownloadsKey)
            }
        }
        return UIMenu(
            title: String(localized: "Concurrent Downloads"),
            options: .singleSelection,
            children: actions,
        )
    }

    func bindToManager() {
        downloadManager.tasksPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newTasks in
                self?.applyUpdate(newTasks)
            }
            .store(in: &cancellables)
    }

    func makeDataSource() -> DownloadsDiffableDataSource {
        DownloadsDiffableDataSource(
            tableView: tableView,
        ) { [weak self] tableView, indexPath, trackID -> UITableViewCell? in
            guard let self,
                  let task = tasksByTrackID[trackID],
                  let cell = tableView.dequeueReusableCell(
                      withIdentifier: DownloadProgressCell.reuseID,
                      for: indexPath,
                  ) as? DownloadProgressCell
            else {
                return UITableViewCell()
            }
            cell.update(with: task)
            return cell
        }
    }

    func applyUpdate(_ newTasks: [ActiveDownloadTask]) {
        let previousTrackIDs = currentTasks.map(\.trackID)
        let newTrackIDs = newTasks.map(\.trackID)

        currentTasks = newTasks
        tasksByTrackID = Dictionary(uniqueKeysWithValues: newTasks.map { ($0.trackID, $0) })
        guard !isShowingRowContextMenu else {
            hasPendingUIRefresh = true
            return
        }

        renderCurrentTasks(
            previousTrackIDs: previousTrackIDs,
            newTrackIDs: newTrackIDs,
        )
    }

    func renderCurrentTasks(
        previousTrackIDs: [String],
        newTrackIDs: [String],
    ) {
        emptyStateView.isHidden = !newTrackIDs.isEmpty

        let identityChanged = previousTrackIDs != newTrackIDs
        guard identityChanged else {
            refreshVisibleCells()
            return
        }

        let shouldAnimate = hasAppliedInitialSnapshot
        var snapshot = NSDiffableDataSourceSnapshot<DownloadsSection, String>()
        snapshot.appendSections([.tasks])
        snapshot.appendItems(newTrackIDs, toSection: .tasks)

        hasAppliedInitialSnapshot = true
        diffableDataSource.apply(snapshot, animatingDifferences: shouldAnimate) { [weak self] in
            self?.refreshVisibleCells()
        }
    }

    func flushPendingUIRefreshIfNeeded() {
        guard hasPendingUIRefresh else {
            return
        }

        hasPendingUIRefresh = false
        renderCurrentTasks(
            previousTrackIDs: diffableDataSource.snapshot().itemIdentifiers,
            newTrackIDs: currentTasks.map(\.trackID),
        )
    }

    func refreshVisibleCells() {
        for cell in tableView.visibleCells {
            guard let progressCell = cell as? DownloadProgressCell,
                  let indexPath = tableView.indexPath(for: cell),
                  currentTasks.indices.contains(indexPath.row)
            else { continue }
            progressCell.update(with: currentTasks[indexPath.row], animated: true)
        }
    }
}

extension DownloadsViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard currentTasks.indices.contains(indexPath.row) else { return }
        let task = currentTasks[indexPath.row]

        if task.state == .failed {
            downloadManager.retryFailed(trackID: task.trackID)
            return
        }

        guard task.state == .waitingForNetwork,
              downloadManager.isPausedForNetwork
        else {
            return
        }

        ConfirmationAlertPresenter.present(
            on: self,
            title: task.title,
            message: downloadConfirmationMessage(),
            confirmTitle: String(localized: "Download"),
        ) { [weak self] in
            self?.downloadManager.allowCellularDownload(trackID: task.trackID)
        }
    }

    private func downloadConfirmationMessage() -> String {
        var messageComponents = [String(localized: "Are you sure you want to download now?")]
        if environment.networkMonitor.connectionType == .cellular {
            messageComponents.append(String(localized: "This will use cellular data."))
        }
        return messageComponents.joined(separator: "\n\n")
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard currentTasks.indices.contains(indexPath.row) else { return nil }
        let task = currentTasks[indexPath.row]

        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let entry = PlaylistEntry(
                trackID: task.trackID,
                title: task.title,
                artistName: task.artistName,
                albumID: task.albumID,
                artworkURL: task.artworkURL?.absoluteString,
            )
            var primaryActions: [UIMenuElement] = []
            if task.state == .waitingForNetwork,
               downloadManager.isPausedForNetwork
            {
                primaryActions.append(UIAction(
                    title: String(localized: "Allow Cellular Download"),
                    image: UIImage(systemName: "antenna.radiowaves.left.and.right"),
                ) { [weak self] _ in
                    self?.downloadManager.allowCellularDownload(trackID: task.trackID)
                })
            }

            let cancelTitle = task.state == .failed
                ? String(localized: "Delete")
                : String(localized: "Cancel Download")
            let cancelAction = UIAction(
                title: cancelTitle,
                image: UIImage(systemName: task.state == .failed ? "trash" : "xmark.circle"),
                attributes: .destructive,
            ) { [weak self] _ in
                self?.downloadManager.cancelTask(trackID: task.trackID)
            }

            return menus.songContext.menu(
                title: task.title,
                for: entry,
                configuration: .init(
                    availablePlaylists: { [weak self] in self?.environment.playlistStore.playlists ?? [] },
                    showInAlbum: { [weak self] in
                        self?.openAlbum(for: task)
                    },
                    goToArtist: ArtistMenuProvider.goToArtist(
                        forTrackID: task.trackID,
                        artistName: task.artistName,
                        environment: environment,
                    ) { [weak self] artist in
                        self?.menus.navigator.open(.artist(artist))
                    },
                    primaryActions: primaryActions,
                    destructiveActions: [cancelAction],
                ),
            )
        }
    }

    func tableView(
        _: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        MenuPreview.targetedPreview(for: configuration, in: tableView)
    }

    func tableView(
        _: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        MenuPreview.targetedPreview(for: configuration, in: tableView)
    }

    func tableView(
        _: UITableView,
        willDisplayContextMenu _: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?,
    ) {
        isShowingRowContextMenu = true
    }

    func tableView(
        _: UITableView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?,
    ) {
        let completeDismissal = { [weak self] in
            self?.isShowingRowContextMenu = false
            self?.flushPendingUIRefreshIfNeeded()
        }

        if let animator {
            animator.addCompletion(completeDismissal)
        } else {
            completeDismissal()
        }
    }

    func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath,
    ) -> UISwipeActionsConfiguration? {
        guard currentTasks.indices.contains(indexPath.row) else { return nil }
        let task = currentTasks[indexPath.row]
        let title = task.state == .failed
            ? String(localized: "Delete")
            : String(localized: "Cancel")
        let action = UIContextualAction(style: .destructive, title: title) { [weak self] _, _, completion in
            self?.downloadManager.cancelTask(trackID: task.trackID)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [action])
    }

    private func openAlbum(for task: ActiveDownloadTask) {
        menus.navigator.open(.album(AlbumReference(downloadTask: task)))
    }
}
