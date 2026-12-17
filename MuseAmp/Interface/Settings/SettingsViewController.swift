//
//  SettingsViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import ConfigurableKit
import SnapKit
import Then
import UIKit

final class SettingsViewController: SafeAreaStackScrollController {
    /// The main Settings page, or a subpage pushed from one of its rows.
    /// Subpages reuse this controller so their rows keep presenting and
    /// pushing from the page that is on screen.
    enum Page {
        case main
        case advanced
    }

    let environment: AppEnvironment
    let page: Page
    private var downloadsObject: ConfigurableObject?
    private var downloadsRowViews: [UIView] = []
    private var songsInBackupObject: ConfigurableObject?
    private var cancellables: Set<AnyCancellable> = []
    private nonisolated(unsafe) var serverConfigurationObserver: (any NSObjectProtocol)?
    var serverProfileView: ConfigurableInfoView?
    lazy var serverProfileImportCoordinator = ServerProfileImportCoordinator(
        viewController: self,
        environment: environment,
        onConfigurationChanged: { [weak self] in
            self?.refreshServerProfile()
        },
    )

    init(environment: AppEnvironment, page: Page = .main) {
        self.environment = environment
        self.page = page
        super.init(nibName: nil, bundle: nil)
        switch page {
        case .main:
            title = String(localized: "Settings")
        case .advanced:
            title = String(localized: "Advanced")
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        scrollView.applySoftEdgeEffects()
        observeDownloadTasks()
        observeServerConfiguration()
    }

    deinit {
        if let serverConfigurationObserver {
            NotificationCenter.default.removeObserver(serverConfigurationObserver)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshDownloadsExplain()
        refreshSongsInBackupExplain()
        refreshServerProfile()
    }

    override func setupContentViews() {
        super.setupContentViews()

        if page == .advanced {
            setupAdvancedContentViews()
            return
        }

        addSection(String(localized: "Server"), rows: [makeServerConfigurationView()])

        addSection(String(localized: "Transfer"), rows: [makeTransferObject().createView()])

        let downloads = makeDownloadsObject()
        downloadsObject = downloads
        downloadsRowViews = addRow(downloads.createView())
        updateDownloadsRowVisibility()

        let songsInBackup = makeSongsInBackupObject()
        songsInBackupObject = songsInBackup
        _ = addRow(songsInBackup.createView())

        addSection(String(localized: "Tweaks"), rows: [
            makeLyricsAutoConvertChineseObject().createView(),
            makeCleanSongTitleObject().createView(),
            makeAdvancedPageObject().createView(),
        ])

        buildFooter()
    }

    func setupAdvancedContentViews() {
        addSection(String(localized: "History"), rows: [
            makePlayHistoryObject().createView(),
            makeSearchHistoryObject().createView(),
        ])

        addSection(String(localized: "Troubleshooting"), rows: [makeLogsObject().createView()])

        addSection(String(localized: "About"), rows: [
            makePrivacyPolicyObject().createView(),
            makeOpenSourceLicensesObject().createView(),
        ])
    }
}

private extension SettingsViewController {
    func addSection(_ title: String? = nil, rows: [UIView]) {
        if let title {
            stackView.addArrangedSubviewWithMargin(
                ConfigurableSectionHeaderView().with(header: title),
            ) { $0.bottom /= 2 }
        }
        stackView.addArrangedSubview(SeparatorView())
        for row in rows {
            _ = addRow(row)
        }
    }

    func addRow(_ view: UIView) -> [UIView] {
        let wrapped = stackView.addArrangedSubviewWithMargin(view)
        let separator = SeparatorView()
        stackView.addArrangedSubview(separator)
        return [wrapped, separator]
    }

    func downloadsExplain() -> String.LocalizationValue {
        let storedSize = ByteCountFormatter.string(
            fromByteCount: environment.downloadStore.localLibraryStorageSize(),
            countStyle: .file,
        )
        return "Download queue, progress, and local storage.\nStored Locally: \(storedSize)"
    }

    func refreshDownloadsExplain() {
        downloadsObject?.explain = downloadsExplain()
    }

    /// The store counts the songs off the main thread; the text shows the
    /// size once it is known.
    func refreshSongsInBackupExplain() {
        guard songsInBackupObject != nil else {
            return
        }
        let store = environment.libraryBackupStore
        Task { [weak self] in
            let size = await store.measureIncludedSize()
            self?.songsInBackupObject?.explain = store.footer(includedSize: size)
        }
    }

    /// The Downloads row shows only while the download queue has tasks,
    /// matching the sidebar's Downloads item.
    func observeDownloadTasks() {
        environment.downloadManager.tasksPublisher
            .map { !$0.isEmpty }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateDownloadsRowVisibility()
            }
            .store(in: &cancellables)
    }

    /// A profile can also be imported by opening a file while this page is on
    /// screen, so the row follows the stored configuration.
    func observeServerConfiguration() {
        serverConfigurationObserver = NotificationCenter.default.addObserver(
            forName: .serverConfigurationDidChange,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshServerProfile()
            }
        }
    }

    func updateDownloadsRowVisibility() {
        let isHidden = environment.downloadManager.tasksPublisher.value.isEmpty
        for view in downloadsRowViews where view.isHidden != isHidden {
            view.isHidden = isHidden
        }
    }
}

extension SettingsViewController {
    func makeDownloadsObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "arrow.down.circle",
            title: "Downloads",
            explain: downloadsExplain(),
            ephemeralAnnotation: .page { [environment] in
                DownloadsViewController(environment: environment)
            },
        )
    }

    func makeSongsInBackupObject() -> ConfigurableObject {
        let store = environment.libraryBackupStore
        #if targetEnvironment(macCatalyst)
            let icon = "externaldrive.badge.timemachine"
        #else
            let icon = "externaldrive.badge.icloud"
        #endif
        return ConfigurableObject(
            icon: icon,
            title: "Include Songs in Backups",
            explain: store.footer(includedSize: store.includedSize),
            key: store.enabledKey,
            defaultValue: false,
            annotation: .toggle,
        )
    }

    func makeLogsObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "doc.text.magnifyingglass",
            title: "View Logs",
            explain: "Inspect file-backed app logs for database, downloads, and indexing issues.",
            ephemeralAnnotation: .page {
                LogViewerController()
            },
        )
    }

    func makeLyricsAutoConvertChineseObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "character.textbox",
            title: "Auto-Convert Chinese Script",
            explain: "Automatically convert lyrics between Simplified and Traditional Chinese to match your system language.",
            key: AppPreferences.lyricsAutoConvertChineseKey,
            defaultValue: false,
            annotation: .toggle,
        )
    }

    func makeCleanSongTitleObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "textformat.abc",
            title: "Clean Song Titles",
            explain: "Remove trailing parenthesized content from song names for a cleaner display.",
            key: AppPreferences.cleanSongTitleKey,
            defaultValue: false,
            annotation: .toggle,
        )
    }

    func buildFooter() {
        let info = Bundle.main.infoDictionary
        let marketingVersion = info?["CFBundleShortVersionString"] as? String ?? "?"
        let buildVersion = info?["CFBundleVersion"] as? String ?? "?"

        let label = UILabel().then {
            $0.text = String(format: String(localized: "Version %@ (%@)"), marketingVersion, buildVersion)
            $0.font = .monospacedSystemFont(
                ofSize: UIFont.preferredFont(forTextStyle: .caption2).pointSize,
                weight: .regular,
            )
            $0.textColor = .tertiaryLabel
            $0.textAlignment = .center
            $0.numberOfLines = 0
        }

        let container = UIView().then {
            $0.addSubview(label)
            label.snp.makeConstraints {
                $0.edges.equalToSuperview().inset(
                    UIEdgeInsets(
                        top: InterfaceStyle.Spacing.small,
                        left: InterfaceStyle.Spacing.small,
                        bottom: InterfaceStyle.Spacing.medium,
                        right: InterfaceStyle.Spacing.small,
                    ),
                )
            }
        }
        stackView.addArrangedSubview(container)
    }
}
