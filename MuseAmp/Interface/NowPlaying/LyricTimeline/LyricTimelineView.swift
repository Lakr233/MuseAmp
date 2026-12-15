import Combine
import SnapKit
import UIKit

@MainActor
final class LyricTimelineView: UIView {
    nonisolated enum Layout {
        static let activeLineAnchorFraction: CGFloat = 1.0 / 3.0
        static let topBlurFraction: CGFloat = activeLineAnchorFraction / 2.0
        static let bottomBlurFraction: CGFloat = 0.28
        static let verticalSpacing: CGFloat = 18
        static let minimumHorizontalInset: CGFloat = 16
        static let topContentInset: CGFloat = 200
        static let bottomContentInset: CGFloat = 248
        static let userInteractionCooldown: TimeInterval = 1.0
        static let loadingIndicatorDelay: TimeInterval = 0.6
    }

    nonisolated enum Item: Sendable, Equatable {
        case spacer(CGFloat)
        case message(String)
        case line(Int, String, Bool)
        case staticLine(Int, String)
    }

    nonisolated enum RowID: Hashable, Sendable {
        case spacer(Int)
        case message(Int, String)
        case line(row: Int, index: Int, text: String)
        case staticLine(row: Int, index: Int, text: String)
    }

    let tableView: UITableView = {
        let tableView = UITableView(frame: UIScreen.main.bounds, style: .plain)
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.insetsContentViewsToSafeArea = false
        tableView.alwaysBounceVertical = true
        tableView.allowsSelection = true
        tableView.delaysContentTouches = false
        tableView.canCancelContentTouches = true
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = LyricTimelineLineStyle.estimatedLineHeight + Layout.verticalSpacing
        tableView.applySoftEdgeEffects()
        return tableView
    }()

    let topBlurView = EdgeFadeBlurView(direction: .blurredTopClearBottom)
    let bottomBlurView = EdgeFadeBlurView(direction: .blurredBottomClearTop)

    private lazy var dataSource = UITableViewDiffableDataSource<Int, RowID>(
        tableView: tableView,
    ) { [weak self] tableView, indexPath, _ in
        self?.makeCell(in: tableView, at: indexPath) ?? UITableViewCell()
    }

    private(set) var items: [Item] = []
    private var rowIDs: [RowID] = []
    private var hasAppliedInitialSnapshot = false
    /// The timeline the visible items were built from. Tap/seek actions must
    /// use this exact instance: re-parsing lyrics from the cache can yield a
    /// different line set than what is rendered, breaking index-based seeks.
    var renderedTimeline: LyricTimeline?

    let environment: AppEnvironment
    lazy var lineMenuProvider: LyricLineMenuProvider = {
        let provider = LyricLineMenuProvider(playbackController: environment.playbackController)
        provider.onSelectAndCopy = { [weak self] lines, selectedIndex in
            self?.presentLyricSelectionSheet(lyrics: lines, activeIndex: selectedIndex)
        }
        return provider
    }()

    var cancellables: Set<AnyCancellable> = []
    let lyricsPhaseSubject = CurrentValueSubject<(trackID: String?, phase: LyricsPhase), Never>((nil, .pending))
    let playbackTimeResetSubject = PassthroughSubject<TimeInterval, Never>()
    let focusSubject = PassthroughSubject<Void, Never>()
    let interactionSubject = PassthroughSubject<Void, Never>()
    var lyricsLoadTask: Task<Void, Never>?
    nonisolated(unsafe) var lyricsUpdateObserver: NSObjectProtocol?
    var userInteractionDeadline: Date = .distantPast

    /// The size the list was last laid out at; a change re-anchors the
    /// active line, whose scroll target depends on the list height.
    private var lastLayoutSize: CGSize = .zero
    /// A line's context menu is open; automatic scrolling waits until it closes.
    var isLineMenuVisible = false

    var isProgrammaticScrollSuppressed: Bool {
        Date() < userInteractionDeadline
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(frame: UIScreen.main.bounds)

        addSubview(tableView)
        addSubview(topBlurView)
        addSubview(bottomBlurView)

        tableView.register(LyricTimelineCell.self, forCellReuseIdentifier: String(describing: LyricTimelineCell.self))
        tableView.register(LyricTimelineSpacerCell.self, forCellReuseIdentifier: String(describing: LyricTimelineSpacerCell.self))
        tableView.register(LyricTimelineMessageCell.self, forCellReuseIdentifier: String(describing: LyricTimelineMessageCell.self))
        tableView.delegate = self
        dataSource.applySnapshotUsingReloadData(makeDiffSnapshot(for: []))

        tableView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        topBlurView.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview()
            make.height.equalToSuperview().multipliedBy(Layout.topBlurFraction)
        }
        bottomBlurView.snp.makeConstraints { make in
            make.leading.trailing.bottom.equalToSuperview()
            make.height.equalToSuperview().multipliedBy(Layout.bottomBlurFraction)
        }

        bindDataSource()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    deinit {
        lyricsLoadTask?.cancel()
        if let lyricsUpdateObserver {
            NotificationCenter.default.removeObserver(lyricsUpdateObserver)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastLayoutSize else { return }
        AppLog.verbose(self, "layoutSubviews size changed from=\(lastLayoutSize) to=\(bounds.size)")
        lastLayoutSize = bounds.size
        // The message row is sized from the list height in heightForRowAt,
        // which UITableView does not ask again on a height-only change.
        let showsMessage = items.contains {
            if case .message = $0 {
                return true
            }
            return false
        }
        if showsMessage {
            dataSource.applySnapshotUsingReloadData(dataSource.snapshot())
        }
        focusSubject.send()
    }

    /// The list may have been anchored while off screen, before its rows
    /// took their on-screen size (a restored session opening Now Playing).
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        focusSubject.send()
    }

    func applySnapshot(_ snapshot: Snapshot) {
        let newItems = snapshot.items
        let nextRowIDs = Self.makeRowIDs(for: newItems)
        let oldHadContent = items.contains { Self.isContentItem($0) }
        let newHasContent = newItems.contains { Self.isContentItem($0) }

        AppLog.verbose(self, "applySnapshot oldCount=\(items.count) newCount=\(newItems.count) oldHadContent=\(oldHadContent) newHasContent=\(newHasContent)")

        if oldHadContent, !newHasContent {
            AppLog.info(self, "applySnapshot fade-out branch oldCount=\(items.count)")
            dismissLineContextMenu()
            items = newItems
            rowIDs = nextRowIDs
            hasAppliedInitialSnapshot = true
            let diffSnapshot = makeDiffSnapshot(for: nextRowIDs)
            Interface.transition(
                with: tableView,
                duration: 0.25,
                options: [.transitionCrossDissolve, .allowUserInteraction],
                animations: { self.dataSource.applySnapshotUsingReloadData(diffSnapshot) },
            )
            return
        }

        if !oldHadContent, newHasContent {
            AppLog.info(self, "applySnapshot fade-in branch newCount=\(newItems.count)")
            items = newItems
            rowIDs = nextRowIDs
            hasAppliedInitialSnapshot = true
            dataSource.applySnapshotUsingReloadData(makeDiffSnapshot(for: nextRowIDs))
            tableView.layoutIfNeeded()
            animateContentFadeIn()
            return
        }

        if !hasAppliedInitialSnapshot || rowIDs != nextRowIDs {
            AppLog.info(self, "applySnapshot structure-changed reload oldCount=\(items.count) newCount=\(newItems.count)")
            dismissLineContextMenu()
            items = newItems
            rowIDs = nextRowIDs
            hasAppliedInitialSnapshot = true
            dataSource.applySnapshotUsingReloadData(makeDiffSnapshot(for: nextRowIDs))
            return
        }

        AppLog.verbose(self, "applySnapshot state-only update count=\(newItems.count)")
        let previousItems = items
        items = newItems
        // Apply active-line alpha directly so the cell's spring fade is not
        // suppressed by a non-animated diffable reconfigure.
        for (row, pair) in zip(previousItems, newItems).enumerated() where pair.0 != pair.1 {
            if case let .line(_, _, isActive) = pair.1,
               let lyricCell = tableView.cellForRow(at: IndexPath(row: row, section: 0)) as? LyricTimelineCell
            {
                lyricCell.applyActive(isActive)
            }
        }
    }

    private func makeCell(in tableView: UITableView, at indexPath: IndexPath) -> UITableViewCell {
        guard items.indices.contains(indexPath.row) else { return UITableViewCell() }
        switch items[indexPath.row] {
        case let .spacer(height):
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: String(describing: LyricTimelineSpacerCell.self),
                for: indexPath,
            ) as? LyricTimelineSpacerCell else { return UITableViewCell() }
            cell.configure(height: height)
            return cell
        case let .message(text):
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: String(describing: LyricTimelineMessageCell.self),
                for: indexPath,
            ) as? LyricTimelineMessageCell else { return UITableViewCell() }
            cell.configure(text: text)
            return cell
        case let .line(_, text, isActive):
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: String(describing: LyricTimelineCell.self),
                for: indexPath,
            ) as? LyricTimelineCell else { return UITableViewCell() }
            cell.configure(text: text, horizontalInset: Layout.minimumHorizontalInset, isActive: isActive)
            return cell
        case let .staticLine(_, text):
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: String(describing: LyricTimelineCell.self),
                for: indexPath,
            ) as? LyricTimelineCell else { return UITableViewCell() }
            cell.configure(text: text, horizontalInset: Layout.minimumHorizontalInset, isActive: true)
            return cell
        }
    }

    private func makeDiffSnapshot(for rowIDs: [RowID]) -> NSDiffableDataSourceSnapshot<Int, RowID> {
        var snapshot = NSDiffableDataSourceSnapshot<Int, RowID>()
        snapshot.appendSections([0])
        snapshot.appendItems(rowIDs, toSection: 0)
        return snapshot
    }

    private static func makeRowIDs(for items: [Item]) -> [RowID] {
        items.enumerated().map { row, item in
            switch item {
            case .spacer:
                .spacer(row)
            case let .message(text):
                .message(row, text)
            case let .line(index, text, _):
                .line(row: row, index: index, text: text)
            case let .staticLine(index, text):
                .staticLine(row: row, index: index, text: text)
            }
        }
    }

    /// A line menu describes rows of the lyrics it was opened on; once those
    /// rows are replaced its actions would target the wrong line or song.
    private func dismissLineContextMenu() {
        tableView.contextMenuInteraction?.dismissMenu()
    }

    private func animateContentFadeIn() {
        let contentCells = tableView.visibleCells
            .compactMap { cell -> (Int, UITableViewCell)? in
                guard let indexPath = tableView.indexPath(for: cell),
                      !(cell is LyricTimelineSpacerCell)
                else { return nil }
                return (indexPath.row, cell)
            }
            .sorted { $0.0 < $1.0 }

        for (order, (_, cell)) in contentCells.enumerated() {
            cell.alpha = 0
            Interface.animate(
                duration: 0.5,
                delay: min(Double(order) * 0.1, 0.5),
                options: [.allowUserInteraction],
                animations: { cell.alpha = 1 },
            )
        }
    }

    private static func isContentItem(_ item: Item) -> Bool {
        if case .spacer = item {
            return false
        }
        return true
    }
}
