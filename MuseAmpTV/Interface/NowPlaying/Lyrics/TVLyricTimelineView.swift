import Combine
import SnapKit
import UIKit

@MainActor
final class TVLyricTimelineView: UIView {
    private nonisolated enum Layout {
        static let userInteractionCooldown: TimeInterval = 1.0
        static let activeLineAnchorFraction: CGFloat = 1.0 / 3.0
        static let topFadeFraction: CGFloat = 0.2
        static let bottomFadeFraction: CGFloat = 0.28
        static let verticalSpacing: CGFloat = 16
        static let spacerHeight: CGFloat = 200
        static let lyricFont = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .systemFont(ofSize: 48, weight: .bold),
        )
        static let activeAlpha: CGFloat = 1.0
        static let inactiveAlpha: CGFloat = 0.25
    }

    private nonisolated enum Item: Sendable, Equatable {
        case spacer(CGFloat)
        case message(String)
        case line(Int, String, Bool)
        case staticLine(Int, String)

        var isContent: Bool {
            if case .spacer = self {
                return false
            }
            return true
        }
    }

    private nonisolated struct ParsedLyrics: Sendable, Equatable {
        let lines: [String]
        let timeline: LyricTimeline?

        static let empty = ParsedLyrics(lines: [], timeline: nil)
    }

    private let tableView: UITableView = {
        let tableView = UITableView(frame: UIScreen.main.bounds, style: .plain)
        tableView.backgroundColor = .clear
        tableView.showsVerticalScrollIndicator = false
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.insetsContentViewsToSafeArea = false
        tableView.alwaysBounceVertical = false
        tableView.allowsSelection = false
        tableView.isUserInteractionEnabled = false
        tableView.delaysContentTouches = false
        tableView.canCancelContentTouches = true
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = ceil(Layout.lyricFont.lineHeight) + Layout.verticalSpacing
        tableView.applySoftEdgeEffects()
        return tableView
    }()

    private let topFadeView = EdgeFadeBlurView(direction: .blurredTopClearBottom)
    private let bottomFadeView = EdgeFadeBlurView(direction: .blurredBottomClearTop)

    private var items: [Item] = []
    private var parsedLyrics: ParsedLyrics = .empty
    private var lastFocusedActiveRow: Int?
    private var cancellables: Set<AnyCancellable> = []
    private let interactionSubject = PassthroughSubject<Void, Never>()
    private let focusSubject = PassthroughSubject<Void, Never>()
    private var userInteractionDeadline: Date = .distantPast

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        addSubview(tableView)
        addSubview(topFadeView)
        addSubview(bottomFadeView)

        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(TVLyricTimelineCell.self, forCellReuseIdentifier: String(describing: TVLyricTimelineCell.self))
        tableView.register(TVLyricTimelineSpacerCell.self, forCellReuseIdentifier: String(describing: TVLyricTimelineSpacerCell.self))
        tableView.register(TVLyricTimelineMessageCell.self, forCellReuseIdentifier: String(describing: TVLyricTimelineMessageCell.self))

        tableView.snp.makeConstraints { $0.edges.equalToSuperview() }
        topFadeView.snp.makeConstraints { make in
            make.leading.trailing.top.equalToSuperview()
            make.height.equalToSuperview().multipliedBy(Layout.topFadeFraction)
        }
        bottomFadeView.snp.makeConstraints { make in
            make.leading.trailing.bottom.equalToSuperview()
            make.height.equalToSuperview().multipliedBy(Layout.bottomFadeFraction)
        }

        bindInteraction()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    // MARK: - Public API

    func update(text: String?, isLoading: Bool, currentTime: TimeInterval) {
        lastFocusedActiveRow = nil
        parsedLyrics = isLoading ? .empty : Self.parseLyrics(from: text)
        applySnapshot(buildSnapshot(isLoading: isLoading, currentTime: currentTime))
        if parsedLyrics.timeline != nil {
            focusCurrentLine()
        }
    }

    func updateCurrentTime(_ currentTime: TimeInterval) {
        guard parsedLyrics.timeline != nil else { return }
        applySnapshot(buildSnapshot(isLoading: false, currentTime: currentTime))
        focusSubject.send()
    }

    func scroll(byLines lines: CGFloat) {
        interactionSubject.send()
        animateScroll(to: clampedOffsetY(tableView.contentOffset.y + lines * tableView.estimatedRowHeight))
    }

    // MARK: - Bindings & Snapshot

    private func bindInteraction() {
        interactionSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                userInteractionDeadline = Date().addingTimeInterval(Layout.userInteractionCooldown)
                setFadeAlpha(0, duration: 0.25)
            }
            .store(in: &cancellables)

        interactionSubject
            .delay(for: .seconds(Layout.userInteractionCooldown + 0.1), scheduler: DispatchQueue.main)
            .sink { [weak self] in
                // Date's >= and <= are back-deployed in the tvOS 27.2 SDK and resolve to a
                // missing symbol on tvOS 27.2 betas; compare the interval instead.
                guard let self, userInteractionDeadline.timeIntervalSinceNow <= 0 else { return }
                setFadeAlpha(1, duration: 1.0)
            }
            .store(in: &cancellables)

        focusSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.focusCurrentLine()
            }
            .store(in: &cancellables)
    }

    private func setFadeAlpha(_ alpha: CGFloat, duration: TimeInterval) {
        Interface.animate(duration: duration) {
            self.topFadeView.alpha = alpha
            self.bottomFadeView.alpha = alpha
        }
    }

    private func applySnapshot(_ newItems: [Item]) {
        let oldHadContent = items.contains(where: \.isContent)
        let newHasContent = newItems.contains(where: \.isContent)

        if oldHadContent, !newHasContent {
            items = newItems
            Interface.transition(with: tableView, duration: 0.25) {
                self.tableView.reloadData()
            }
            return
        }

        if !oldHadContent, newHasContent {
            items = newItems
            tableView.reloadData()
            tableView.layoutIfNeeded()
            animateContentFadeIn()
            return
        }

        let structureChanged = items.count != newItems.count
            || zip(items, newItems).contains { old, new in
                switch (old, new) {
                case (.spacer, .spacer): false
                case let (.message(a), .message(b)): a != b
                case let (.line(a, textA, _), .line(b, textB, _)): a != b || textA != textB
                case let (.staticLine(a, textA), .staticLine(b, textB)): a != b || textA != textB
                default: true
                }
            }

        items = newItems
        if structureChanged {
            tableView.reloadData()
            return
        }

        for cell in tableView.visibleCells {
            guard let indexPath = tableView.indexPath(for: cell),
                  items.indices.contains(indexPath.row),
                  case let .line(_, _, isActive) = items[indexPath.row],
                  let lyricCell = cell as? TVLyricTimelineCell
            else { continue }
            lyricCell.applyActive(isActive)
        }
    }

    private func animateContentFadeIn() {
        let contentCells = tableView.visibleCells
            .compactMap { cell -> (Int, UITableViewCell)? in
                guard let indexPath = tableView.indexPath(for: cell),
                      !(cell is TVLyricTimelineSpacerCell)
                else { return nil }
                return (indexPath.row, cell)
            }
            .sorted { $0.0 < $1.0 }

        for (order, (_, cell)) in contentCells.enumerated() {
            cell.alpha = 0
            Interface.animate(duration: 0.5, delay: min(Double(order) * 0.1, 0.5)) {
                cell.alpha = 1
            }
        }
    }

    private func buildSnapshot(isLoading: Bool, currentTime: TimeInterval) -> [Item] {
        if isLoading {
            return [.spacer(Layout.spacerHeight), .spacer(Layout.spacerHeight)]
        }
        guard !parsedLyrics.lines.isEmpty else {
            return [
                .spacer(Layout.spacerHeight),
                .message(String(localized: "No lyrics available")),
                .spacer(Layout.spacerHeight),
            ]
        }

        var result: [Item] = [.spacer(Layout.spacerHeight)]
        if let timeline = parsedLyrics.timeline {
            let activeRange = timeline.activeLineRange(at: currentTime)
            for (index, text) in parsedLyrics.lines.enumerated() {
                result.append(.line(index, text, activeRange?.contains(index) ?? false))
            }
        } else {
            for (index, text) in parsedLyrics.lines.enumerated() {
                result.append(.staticLine(index, text))
            }
        }
        result.append(.spacer(Layout.spacerHeight))
        return result
    }

    private nonisolated static func parseLyrics(from lyricsText: String?) -> ParsedLyrics {
        guard let trimmed = lyricsText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return .empty }

        let timeline = LyricTimeline(lrc: trimmed)
        if timeline.isSynced {
            return ParsedLyrics(lines: timeline.lines.map(\.text), timeline: timeline)
        }
        if !timeline.lines.isEmpty {
            return ParsedLyrics(lines: timeline.lines.map(\.text).filter { !$0.isEmpty }, timeline: nil)
        }
        return ParsedLyrics(lines: LyricParser.plainLines(from: trimmed), timeline: nil)
    }

    // MARK: - Scroll Helpers

    private func focusCurrentLine() {
        // Date's >= and <= are back-deployed in the tvOS 27.2 SDK and resolve to a
        // missing symbol on tvOS 27.2 betas; compare the interval instead.
        guard userInteractionDeadline.timeIntervalSinceNow <= 0,
              tableView.bounds.height > 0,
              let activeRow = items.firstIndex(where: {
                  if case let .line(_, _, isActive) = $0 {
                      return isActive
                  }
                  return false
              }),
              activeRow != lastFocusedActiveRow || tableView.contentOffset == .zero
        else { return }

        lastFocusedActiveRow = activeRow
        layoutIfNeeded()

        let cellRect = tableView.rectForRow(at: IndexPath(row: activeRow, section: 0))
        let clampedY = clampedOffsetY(cellRect.midY - tableView.bounds.height * Layout.activeLineAnchorFraction)
        guard abs(tableView.contentOffset.y - clampedY) > 5 else { return }

        if window != nil {
            animateScroll(to: clampedY)
        } else {
            tableView.setContentOffset(CGPoint(x: 0, y: clampedY), animated: false)
        }
    }

    private func animateScroll(to targetY: CGFloat) {
        Interface.smoothSpringAnimate {
            self.tableView.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
            self.layoutIfNeeded()
        }
    }

    private func clampedOffsetY(_ offsetY: CGFloat) -> CGFloat {
        min(max(offsetY, 0), max(tableView.contentSize.height - tableView.bounds.height, 0))
    }
}

extension TVLyricTimelineView: UITableViewDataSource, UITableViewDelegate {
    func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        items.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard items.indices.contains(indexPath.row) else { return UITableViewCell() }
        switch items[indexPath.row] {
        case let .spacer(height):
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: String(describing: TVLyricTimelineSpacerCell.self),
                for: indexPath,
            ) as? TVLyricTimelineSpacerCell else { return UITableViewCell() }
            cell.configure(height: height)
            return cell
        case let .message(text):
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: String(describing: TVLyricTimelineMessageCell.self),
                for: indexPath,
            ) as? TVLyricTimelineMessageCell else { return UITableViewCell() }
            cell.configure(text: text)
            return cell
        case let .line(_, text, isActive):
            return dequeueLyricCell(in: tableView, at: indexPath, text: text, isActive: isActive)
        case let .staticLine(_, text):
            return dequeueLyricCell(in: tableView, at: indexPath, text: text, isActive: true)
        }
    }

    func tableView(_: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard items.indices.contains(indexPath.row), case .message = items[indexPath.row] else {
            return UITableView.automaticDimension
        }
        return max(44, tableView.bounds.height - Layout.spacerHeight * 2)
    }

    private func dequeueLyricCell(
        in tableView: UITableView,
        at indexPath: IndexPath,
        text: String,
        isActive: Bool,
    ) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: String(describing: TVLyricTimelineCell.self),
            for: indexPath,
        ) as? TVLyricTimelineCell else { return UITableViewCell() }
        cell.configure(text: text, isActive: isActive, font: Layout.lyricFont, activeAlpha: Layout.activeAlpha, inactiveAlpha: Layout.inactiveAlpha)
        return cell
    }
}

private class TVLyricBaseCell: UITableViewCell {
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        isUserInteractionEnabled = false
        focusStyle = .custom
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override var canBecomeFocused: Bool {
        false
    }
}

private final class TVLyricTimelineCell: TVLyricBaseCell {
    private let lyricLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .natural
        label.lineBreakMode = .byWordWrapping
        label.textColor = .white
        label.adjustsFontForContentSizeCategory = true
        label.isUserInteractionEnabled = false
        return label
    }()

    private var isActive: Bool?
    private var activeAlpha: CGFloat = 1.0
    private var inactiveAlpha: CGFloat = 0.25

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(lyricLabel)
        lyricLabel.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview().inset(8)
            make.leading.trailing.equalToSuperview().inset(64)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isActive = nil
        lyricLabel.text = nil
        lyricLabel.alpha = 0
        alpha = 1
    }

    func configure(text: String, isActive: Bool, font: UIFont, activeAlpha: CGFloat, inactiveAlpha: CGFloat) {
        self.activeAlpha = activeAlpha
        self.inactiveAlpha = inactiveAlpha
        lyricLabel.font = font
        lyricLabel.text = text.isEmpty ? " " : text
        applyActive(isActive)
    }

    func applyActive(_ active: Bool) {
        guard isActive != active else { return }
        let shouldAnimate = isActive != nil
        isActive = active
        let targetAlpha = active ? activeAlpha : inactiveAlpha
        if shouldAnimate {
            Interface.smoothSpringAnimate { self.lyricLabel.alpha = targetAlpha }
        } else {
            lyricLabel.alpha = targetAlpha
        }
    }
}

private final class TVLyricTimelineMessageCell: TVLyricBaseCell {
    private let messageLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = UIColor.white.withAlphaComponent(0.72)
        label.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 36, weight: .medium))
        label.adjustsFontForContentSizeCategory = true
        return label
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(messageLabel)
        messageLabel.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.leading.greaterThanOrEqualToSuperview().offset(64)
            make.trailing.lessThanOrEqualToSuperview().offset(-64)
            make.top.greaterThanOrEqualToSuperview().offset(16)
            make.bottom.lessThanOrEqualToSuperview().offset(-16)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        messageLabel.text = nil
        alpha = 1
    }

    func configure(text: String) {
        messageLabel.text = text
    }
}

private final class TVLyricTimelineSpacerCell: TVLyricBaseCell {
    private let spacerView = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(spacerView)
    }

    func configure(height: CGFloat) {
        spacerView.snp.remakeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.top.bottom.equalToSuperview().priority(.high)
            make.height.equalTo(height)
            make.width.greaterThanOrEqualTo(10)
        }
    }
}
