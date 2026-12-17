//
//  NowPlayingListSectionView.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpPlayerKit
import SnapKit
import UIKit

@MainActor
final class NowPlayingListSectionView: UIView, UITableViewDelegate {
    nonisolated enum Layout {
        static let verticalInset: CGFloat = 12
        static let horizontalInset: CGFloat = 20
        static let headerSpacerHeight: CGFloat = 100
        static let sectionHeaderHeight: CGFloat = 56
        static let queueRowHeight: CGFloat = 56
        static let activeRowAnchorFraction: CGFloat = 1.0 / 3.0
        static let footerSpacerHeight: CGFloat = 100
        static let programmaticScrollBlockDuration: TimeInterval = 1.0
        /// Played songs listed above the current one.
        static let maxVisibleHistoryTracks = 10
        /// Songs listed after the current one, which is not counted. When
        /// more follow, the footer counts every song after the current one.
        static let maxVisibleUpcomingTracks = 100
        static let footerRowHeight: CGFloat = 44
        static let queueRowInsets = UIEdgeInsets(
            top: 6,
            left: horizontalInset,
            bottom: 6,
            right: horizontalInset,
        )
    }

    enum Palette {
        static let rowHighlightColor = UIColor.white.withAlphaComponent(0.08)
    }

    nonisolated enum QueueSection: Int, CaseIterable, Hashable, Sendable {
        case history
        case controls
        case queue
        case footer
    }

    var onToggleShuffle: () -> Void = {}
    var onCycleRepeatMode: () -> Void = {}
    var onSelectQueueTrack: (Int) -> Void = { _ in }
    /// The queue rows' menus and swipes (plan §4.2).
    var menus: MenuHost?
    /// The latest queue, waiting while a row's menu is open.
    private var heldQueue: (queue: [PlaybackTrack], playerIndex: Int?, repeatMode: RepeatMode)?

    let queueTableView: UITableView = {
        let tableView = UITableView(frame: UIScreen.main.bounds, style: .plain)
        let verticalInsets = UIEdgeInsets(top: Layout.verticalInset, left: 0, bottom: Layout.verticalInset, right: 0)
        tableView.backgroundColor = .clear
        tableView.clipsToBounds = false
        tableView.allowsSelection = true
        tableView.contentInset = verticalInsets
        tableView.scrollIndicatorInsets = verticalInsets
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.alwaysBounceVertical = false
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.insetsContentViewsToSafeArea = false
        tableView.rowHeight = Layout.queueRowHeight
        tableView.sectionFooterHeight = 0
        tableView.sectionHeaderTopPadding = 0
        tableView.applySoftEdgeEffects()
        tableView.register(AmSongCell.self, forCellReuseIdentifier: AmSongCell.reuseID)
        tableView.register(NowPlayingQueueHeaderCell.self, forCellReuseIdentifier: NowPlayingQueueHeaderCell.reuseID)
        tableView.register(NowPlayingQueueEmptyCell.self, forCellReuseIdentifier: NowPlayingQueueEmptyCell.reuseID)
        tableView.register(NowPlayingQueueFooterCell.self, forCellReuseIdentifier: NowPlayingQueueFooterCell.reuseID)
        return tableView
    }()

    lazy var dataSource: UITableViewDiffableDataSource<QueueSection, NowPlayingQueueRowID> = {
        let source = UITableViewDiffableDataSource<QueueSection, NowPlayingQueueRowID>(
            tableView: queueTableView,
        ) { [weak self] tableView, indexPath, rowID in
            self?.makeCell(in: tableView, at: indexPath, rowID: rowID) ?? UITableViewCell()
        }
        source.defaultRowAnimation = .fade
        return source
    }()

    var queueSnapshot: NowPlayingQueueSnapshot = .empty
    var itemsByRowID: [NowPlayingQueueRowID: NowPlayingQueueItemContent] = [:]
    var playerIndex: Int?
    var isShuffleFeedbackActive = false
    var hasAppliedInitialSnapshot = false
    var pendingAutoScrollToQueueStart = false
    var needsInitialAutoScrollOnPresent = true
    var programmaticScrollBlockDeadline: Date = .distantPast
    var pendingProgrammaticScrollRetry: DispatchWorkItem?
    let headerSpacerView = UIView()
    let footerSpacerView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        headerSpacerView.backgroundColor = .clear
        footerSpacerView.backgroundColor = .clear
        headerSpacerView.frame = CGRect(x: 0, y: 0, width: 1, height: Layout.headerSpacerHeight)
        footerSpacerView.frame = CGRect(x: 0, y: 0, width: 1, height: Layout.footerSpacerHeight)
        queueTableView.tableHeaderView = headerSpacerView
        queueTableView.tableFooterView = footerSpacerView
        queueTableView.delegate = self

        addSubview(queueTableView)
        queueTableView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        updateQueue(queue: [], playerIndex: nil, repeatMode: .off)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    /// Now Playing closing with a row's menu open (L4).
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            menus?.releaseContextMenuHold()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateSpacerFramesIfNeeded()
        performPendingAutoScrollIfNeeded(animated: true)
    }

    /// A change under an open row menu waits until the menu has gone, so
    /// the rows do not move under it (plan §8.1, review L9). Only the latest
    /// queue waits.
    func updateQueue(
        queue: [PlaybackTrack],
        playerIndex: Int?,
        repeatMode: RepeatMode,
    ) {
        guard let menus, menus.isShowingContextMenu else {
            applyQueue(queue: queue, playerIndex: playerIndex, repeatMode: repeatMode)
            return
        }
        let isFirstHeld = heldQueue == nil
        heldQueue = (queue, playerIndex, repeatMode)
        guard isFirstHeld else { return }
        menus.afterContextMenuCloses { [weak self] in
            guard let self, let held = heldQueue else { return }
            heldQueue = nil
            applyQueue(queue: held.queue, playerIndex: held.playerIndex, repeatMode: held.repeatMode)
        }
    }

    private func applyQueue(
        queue: [PlaybackTrack],
        playerIndex: Int?,
        repeatMode: RepeatMode,
    ) {
        let nextSnapshot = NowPlayingQueueSnapshot.make(
            queue: queue,
            playerIndex: playerIndex,
            repeatMode: repeatMode,
            isShuffleFeedbackActive: isShuffleFeedbackActive,
            title: String(localized: "Player Queue"),
        )
        let previousSnapshot = queueSnapshot
        let previousItemsByID = itemsByRowID
        let didPlayerIndexChange = self.playerIndex != playerIndex

        let didStructureChange = !hasAppliedInitialSnapshot
            || previousSnapshot.historyItems.map(\.id) != nextSnapshot.historyItems.map(\.id)
            || previousSnapshot.upcomingItems.map(\.id) != nextSnapshot.upcomingItems.map(\.id)
            || (previousSnapshot.footerContent != nil) != (nextSnapshot.footerContent != nil)

        var nextItemsByID: [NowPlayingQueueRowID: NowPlayingQueueItemContent] = [:]
        nextItemsByID.reserveCapacity(nextSnapshot.historyItems.count + nextSnapshot.upcomingItems.count)
        for item in nextSnapshot.historyItems {
            nextItemsByID[item.id] = item
        }
        for item in nextSnapshot.upcomingItems {
            nextItemsByID[item.id] = item
        }

        queueSnapshot = nextSnapshot
        itemsByRowID = nextItemsByID
        self.playerIndex = playerIndex

        if didPlayerIndexChange {
            pendingAutoScrollToQueueStart = true
            if hasAppliedInitialSnapshot {
                blockProgrammaticScroll()
            }
        }

        var itemsToReconfigure: [NowPlayingQueueRowID] = []
        if hasAppliedInitialSnapshot {
            for (id, item) in nextItemsByID where previousItemsByID[id] != nil && previousItemsByID[id] != item {
                itemsToReconfigure.append(id)
            }
            if previousSnapshot.headerContent != nextSnapshot.headerContent {
                itemsToReconfigure.append(.controls)
            }
            if previousSnapshot.footerContent != nil,
               nextSnapshot.footerContent != nil,
               previousSnapshot.footerContent != nextSnapshot.footerContent
            {
                itemsToReconfigure.append(.footer)
            }
        }

        AppLog.info(
            self,
            "queue refresh apply total=\(queue.count) history=\(nextSnapshot.historyItems.count) upcoming=\(nextSnapshot.upcomingItems.count) playerIndex=\(playerIndex.map(String.init) ?? "nil") repeatMode=\(String(describing: repeatMode)) structureChanged=\(didStructureChange) reconfigureCount=\(itemsToReconfigure.count) playerChanged=\(didPlayerIndexChange)",
        )

        guard didStructureChange || !itemsToReconfigure.isEmpty else {
            performPendingAutoScrollIfNeeded(animated: false)
            return
        }

        var diffSnapshot = NSDiffableDataSourceSnapshot<QueueSection, NowPlayingQueueRowID>()
        diffSnapshot.appendSections(QueueSection.allCases)
        diffSnapshot.appendItems(nextSnapshot.historyItems.map(\.id), toSection: .history)
        diffSnapshot.appendItems([.controls], toSection: .controls)
        diffSnapshot.appendItems(
            nextSnapshot.upcomingItems.isEmpty ? [.emptyQueue] : nextSnapshot.upcomingItems.map(\.id),
            toSection: .queue,
        )
        if nextSnapshot.footerContent != nil {
            diffSnapshot.appendItems([.footer], toSection: .footer)
        }
        if !itemsToReconfigure.isEmpty {
            diffSnapshot.reconfigureItems(itemsToReconfigure)
        }

        let shouldAnimate = hasAppliedInitialSnapshot && didStructureChange
        hasAppliedInitialSnapshot = true
        dataSource.apply(diffSnapshot, animatingDifferences: shouldAnimate) { [weak self] in
            guard let self else { return }
            performPendingAutoScrollIfNeeded(animated: true)
            AppLog.info(
                self,
                "queue snapshot finished visibleRows=\(queueTableView.indexPathsForVisibleRows?.count ?? 0)",
            )
        }
    }

    func setShuffleFeedbackActive(_ isActive: Bool) {
        guard isShuffleFeedbackActive != isActive else { return }
        isShuffleFeedbackActive = isActive
        let header = queueSnapshot.headerContent
        queueSnapshot = NowPlayingQueueSnapshot(
            historyItems: queueSnapshot.historyItems,
            upcomingItems: queueSnapshot.upcomingItems,
            headerContent: NowPlayingQueueHeaderContent(
                title: header.title,
                repeatMode: header.repeatMode,
                isShuffleFeedbackActive: isActive,
                isShuffleEnabled: header.isShuffleEnabled,
            ),
            footerContent: queueSnapshot.footerContent,
        )
        var snapshot = dataSource.snapshot()
        guard snapshot.indexOfItem(.controls) != nil else { return }
        snapshot.reconfigureItems([.controls])
        dataSource.apply(snapshot, animatingDifferences: queueTableView.window != nil)
    }

    func displayItem(at indexPath: IndexPath) -> NowPlayingQueueItemContent? {
        guard let rowID = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return itemsByRowID[rowID]
    }

    func updateSpacerFramesIfNeeded() {
        let targetWidth = max(queueTableView.bounds.width, 1)
        let headerFrame = CGRect(x: 0, y: 0, width: targetWidth, height: Layout.headerSpacerHeight)
        let footerFrame = CGRect(x: 0, y: 0, width: targetWidth, height: Layout.footerSpacerHeight)

        if headerSpacerView.frame != headerFrame {
            headerSpacerView.frame = headerFrame
            queueTableView.tableHeaderView = headerSpacerView
        }
        if footerSpacerView.frame != footerFrame {
            footerSpacerView.frame = footerFrame
            queueTableView.tableFooterView = footerSpacerView
        }
    }

    private func makeCell(
        in tableView: UITableView,
        at indexPath: IndexPath,
        rowID: NowPlayingQueueRowID,
    ) -> UITableViewCell {
        switch rowID {
        case .controls:
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: NowPlayingQueueHeaderCell.reuseID,
                for: indexPath,
            ) as? NowPlayingQueueHeaderCell else {
                return UITableViewCell()
            }
            cell.configure(
                content: queueSnapshot.headerContent,
                onShuffleTap: { [weak self] in self?.onToggleShuffle() },
                onRepeatTap: { [weak self] in self?.onCycleRepeatMode() },
            )
            return cell

        case .emptyQueue:
            return tableView.dequeueReusableCell(
                withIdentifier: NowPlayingQueueEmptyCell.reuseID,
                for: indexPath,
            )

        case .footer:
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: NowPlayingQueueFooterCell.reuseID,
                for: indexPath,
            ) as? NowPlayingQueueFooterCell else {
                return UITableViewCell()
            }
            if let footerContent = queueSnapshot.footerContent {
                cell.configure(content: footerContent)
            }
            return cell

        case .track:
            guard let item = itemsByRowID[rowID],
                  let cell = tableView.dequeueReusableCell(
                      withIdentifier: AmSongCell.reuseID,
                      for: indexPath,
                  ) as? AmSongCell
            else {
                return UITableViewCell()
            }
            cell.configure(content: SongRowContent(
                title: item.title,
                subtitle: item.subtitle,
                trailingText: item.positionText,
                artworkURL: item.artworkURL,
                appearanceStyle: .nowPlaying,
            ))
            // These rows have a fixed height, so their text keeps its default size.
            cell.minimumContentSizeCategory = .large
            cell.maximumContentSizeCategory = .large
            cell.setRowInsets(Layout.queueRowInsets)
            cell.backgroundColor = .clear
            cell.contentView.backgroundColor = item.isCurrent ? Palette.rowHighlightColor : .clear
            cell.contentView.layer.cornerRadius = traitCollection.horizontalSizeClass == .regular ? 8 : 0
            cell.contentView.alpha = item.isPlayed ? 0.58 : 1
            cell.separatorInset = .zero
            cell.layoutMargins = .zero
            applyMenuAccessibilityActions(to: cell, at: indexPath)
            return cell
        }
    }
}
