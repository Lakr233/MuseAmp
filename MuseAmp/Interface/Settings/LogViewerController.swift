//
//  LogViewerController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import SnapKit
import UIKit

final class LogViewerController: UIViewController, UISearchResultsUpdating {
    fileprivate nonisolated enum LogLevel: String, CaseIterable {
        case verbose
        case info
        case warning
        case error
        case critical

        var title: String {
            switch self {
            case .verbose: String(localized: "Verbose")
            case .info: String(localized: "Info")
            case .warning: String(localized: "Warning")
            case .error: String(localized: "Error")
            case .critical: String(localized: "Critical")
            }
        }
    }

    fileprivate nonisolated struct LogLine: Hashable {
        let id: Int
        let timestamp: String
        let level: LogLevel
        let category: String
        let message: String

        var searchText: String {
            [timestamp, level.rawValue, category, message]
                .filter { !$0.isEmpty }
                .joined(separator: " | ")
        }
    }

    private let tableView = UITableView(frame: UIScreen.main.bounds, style: .plain)
    private let searchController = UISearchController(searchResultsController: nil)
    private let emptyLabel: UILabel = {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .body)
        label.textAlignment = .center
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        return label
    }()

    private lazy var dataSource = UITableViewDiffableDataSource<Int, LogLine>(tableView: tableView) { tableView, indexPath, line in
        let cell = tableView.dequeueReusableCell(withIdentifier: LogCell.reuseID, for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.text = line.message
        content.textProperties.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        content.textProperties.numberOfLines = 0
        content.textProperties.color = Self.color(for: line.level)
        content.secondaryText = [line.timestamp, line.category].joinedForDisplay
        content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 9, weight: .regular)
        content.secondaryTextProperties.numberOfLines = 1
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.backgroundColor = .systemBackground
        return cell
    }

    private var allLines: [LogLine] = []
    private var displayLines: [LogLine] = []
    private var selectedLevels = Set(LogLevel.allCases)
    private var selectedCategories: Set<String> = []
    private var allCategories: Set<String> = []

    private var searchQuery: String {
        searchController.searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var isSearching: Bool {
        searchController.isActive && !searchQuery.isEmpty
    }

    init() {
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Logs")
        view.backgroundColor = .systemBackground

        setupSearchController()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak self] completion in
                    completion(self?.createMenuElements() ?? [])
                },
            ]),
        )
        setupTableView()
        applyFilters()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        tableView.updateSoftEdgeClearance(in: self)
    }

    func updateSearchResults(for _: UISearchController) {
        applySearchAndSnapshot()
    }
}

private extension LogViewerController {
    func setupSearchController() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = String(localized: "Search logs...")
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = true
    }

    func setupTableView() {
        tableView.register(LogCell.self, forCellReuseIdentifier: LogCell.reuseID)
        tableView.estimatedRowHeight = 60
        tableView.rowHeight = UITableView.automaticDimension
        tableView.separatorStyle = .singleLine
        tableView.backgroundColor = .systemBackground
        tableView.applySoftEdgeEffects()
        view.addSubview(tableView)
        tableView.snp.makeConstraints { $0.edges.equalToSuperview() }
        tableView.dataSource = dataSource
    }

    func createMenuElements() -> [UIMenuElement] {
        let levelMenu = UIMenu(
            title: String(localized: "Filter by Level"),
            image: UIImage(systemName: "slider.horizontal.3"),
            children: LogLevel.allCases.map { level in
                UIAction(
                    title: level.title,
                    image: selectedLevels.contains(level) ? UIImage(systemName: "checkmark") : nil,
                ) { [weak self] _ in
                    guard let self else { return }
                    toggle(level, in: &selectedLevels)
                }
            },
        )

        let categoryMenu = UIMenu(
            title: String(localized: "Filter by Category"),
            image: UIImage(systemName: "tag"),
            children: buildCategoryActions(),
        )

        let refreshAction = UIAction(
            title: String(localized: "Refresh"),
            image: UIImage(systemName: "arrow.clockwise"),
        ) { [weak self] _ in
            self?.applyFilters()
        }

        let shareMenu = UIMenu(
            title: String(localized: "Share"),
            image: UIImage(systemName: "square.and.arrow.up"),
            children: [
                UIAction(title: String(localized: "Current Log"), image: UIImage(systemName: "doc.text")) { [weak self] _ in
                    self?.shareCurrentLog()
                },
                UIAction(title: String(localized: "All Logs"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                    self?.shareAllLogs()
                },
            ],
        )

        let clearAction = UIAction(
            title: String(localized: "Clear"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive,
        ) { [weak self] _ in
            self?.confirmClearLog()
        }

        return [
            levelMenu,
            categoryMenu,
            UIMenu(options: .displayInline, children: [refreshAction]),
            UIMenu(options: .displayInline, children: [shareMenu, clearAction]),
        ]
    }

    func buildCategoryActions() -> [UIMenuElement] {
        guard !allCategories.isEmpty else {
            return [UIAction(title: String(localized: "No categories")) { _ in }]
        }

        var actions: [UIMenuElement] = [
            UIAction(
                title: String(localized: "All Categories"),
                image: selectedCategories.isEmpty ? UIImage(systemName: "checkmark") : nil,
            ) { [weak self] _ in
                guard let self else { return }
                selectedCategories.removeAll()
                applyFilters()
            },
        ]

        actions.append(contentsOf: allCategories.sorted().map { category in
            UIAction(
                title: category,
                image: selectedCategories.contains(category) ? UIImage(systemName: "checkmark") : nil,
            ) { [weak self] _ in
                guard let self else { return }
                toggle(category, in: &selectedCategories)
            }
        })
        return actions
    }

    func toggle<T: Hashable>(_ value: T, in set: inout Set<T>) {
        if set.remove(value) == nil {
            set.insert(value)
        }
        applyFilters()
    }

    func applyFilters() {
        allLines = parseLogLines()
        applySearchAndSnapshot()
    }

    func applySearchAndSnapshot() {
        let query = searchQuery
        if searchController.isActive, !query.isEmpty {
            displayLines = allLines.filter { $0.searchText.localizedCaseInsensitiveContains(query) }
        } else {
            displayLines = allLines
        }

        if displayLines.isEmpty {
            emptyLabel.text = isSearching ? String(localized: "No matching logs.") : String(localized: "No logs yet.")
            tableView.backgroundView = emptyLabel
        } else {
            tableView.backgroundView = nil
        }

        var snapshot = NSDiffableDataSourceSnapshot<Int, LogLine>()
        snapshot.appendSections([0])
        snapshot.appendItems(displayLines, toSection: 0)
        dataSource.apply(snapshot, animatingDifferences: false)
        scrollToBottom()
    }

    func parseLogLines() -> [LogLine] {
        let rawLines = AppLog.currentLogContent().split(separator: "\n", omittingEmptySubsequences: false)
        var parsed: [LogLine] = []
        var currentCategory = "App"
        var categories = Set<String>()
        var nextID = 0

        for rawLine in rawLines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("["), line.hasSuffix("]"), !line.contains("|") {
                let extracted = String(line.dropFirst().dropLast())
                guard !extracted.isEmpty else { continue }
                currentCategory = extracted
                categories.insert(currentCategory)
                continue
            }

            let parsedLine = parseDogLine(line, category: currentCategory, id: nextID)
            nextID += 1
            categories.insert(parsedLine.category)

            guard selectedLevels.contains(parsedLine.level) else { continue }
            if !selectedCategories.isEmpty, !selectedCategories.contains(parsedLine.category) {
                continue
            }
            parsed.append(parsedLine)
        }

        allCategories = categories
        return parsed
    }

    func parseDogLine(_ line: String, category: String, id: Int) -> LogLine {
        if line.hasPrefix("* |") {
            let parts = line.dropFirst(3).split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            if parts.count == 3 {
                return LogLine(
                    id: id,
                    timestamp: parts[1].trimmingCharacters(in: .whitespacesAndNewlines),
                    level: LogLevel(rawValue: parts[0].trimmingCharacters(in: .whitespacesAndNewlines)) ?? .info,
                    category: category,
                    message: parts[2].trimmingCharacters(in: .whitespacesAndNewlines),
                )
            }
        }
        return LogLine(id: id, timestamp: "", level: .info, category: category, message: line)
    }

    func scrollToBottom() {
        guard !displayLines.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, !displayLines.isEmpty else { return }
            tableView.scrollToRow(at: IndexPath(row: displayLines.count - 1, section: 0), at: .bottom, animated: false)
        }
    }

    func shareCurrentLog() {
        let currentLog = AppLog.currentLogContent().trimmingCharacters(in: .whitespacesAndNewlines)
        ActivitySheetPresenter.present(
            on: self,
            items: [currentLog.isEmpty ? String(localized: "No logs yet.") : currentLog],
            barButtonItem: navigationItem.rightBarButtonItem,
        )
    }

    func shareAllLogs() {
        let files = AppLog.allLogFiles().filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !files.isEmpty else {
            shareCurrentLog()
            return
        }
        ActivitySheetPresenter.present(on: self, items: files, barButtonItem: navigationItem.rightBarButtonItem)
    }

    func confirmClearLog() {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Clear Logs"),
            message: String(localized: "This removes all log output from the current file log store."),
            confirmTitle: String(localized: "Clear"),
            confirmStyle: .destructive,
        ) { [weak self] in
            self?.clearLog()
        }
    }

    func clearLog() {
        do {
            try AppLog.clearLogs()
            applyFilters()
        } catch {
            AppLog.error(self, "clearLog - failed: \(error.localizedDescription)")
            ConfirmationAlertPresenter.presentNotice(
                on: self,
                title: String(localized: "Clear Failed"),
                message: error.localizedDescription,
            )
        }
    }

    static func color(for level: LogLevel) -> UIColor {
        switch level {
        case .verbose: .tertiaryLabel
        case .info: .label
        case .warning: .systemOrange
        case .error, .critical: .systemRed
        }
    }
}

private final class LogCell: TableBaseCell {}
