//
//  SyncTransferProgressViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import ConfigurableKit
import UIKit

final class SyncTransferProgressViewController: SyncStackViewController {
    enum Phase {
        case fetchingManifest
        case comparing(totalSongs: Int, missingSongs: Int)
        case downloading(current: Int, total: Int, title: String)
        case importing(current: Int, total: Int)
        case complete(imported: Int, skipped: Int, failed: Int)
        case interrupted(String)
    }

    let session: SyncTransferSession
    let endpoint: SyncEndpoint
    let token: String
    let screenAwakeCoordinator: ScreenAwakeCoordinator

    private var phase: Phase = .fetchingManifest
    private var transferTask: Task<Void, Never>?
    private lazy var backgroundInterruptionObserver = SyncBackgroundInterruptionObserver { [weak self] in
        MainActor.assumeIsolated {
            self?.handleBackgroundInterruption()
        }
    }

    private var lastProgressRefreshDate: Date = .distantPast

    init(
        session: SyncTransferSession,
        endpoint: SyncEndpoint,
        token: String,
        screenAwakeCoordinator: ScreenAwakeCoordinator,
    ) {
        self.session = session
        self.endpoint = endpoint
        self.token = token
        self.screenAwakeCoordinator = screenAwakeCoordinator
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Transferring")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    deinit {
        let session = self.session
        transferTask?.cancel()
        Task { @MainActor in
            session.stopReceiver()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        backgroundInterruptionObserver.start()
        startTransfer()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        screenAwakeCoordinator.acquire(.syncSession, owner: self)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        screenAwakeCoordinator.release(.syncSession, owner: self)
        // Leaving stops the transfer; whatever finished downloading is still
        // imported before this controller (and its session) goes away.
        if isLeavingNavigationStack {
            transferTask?.cancel()
        }
    }

    override func setupContentViews() {
        super.setupContentViews()

        addSectionHeader("Transfer")
        switch phase {
        case .fetchingManifest:
            addInfoView(
                title: "Status",
                value: String(localized: "Fetching song list..."),
                description: String(localized: "Asking the sender for the current transfer manifest and song metadata."),
            )

        case let .comparing(totalSongs, missingSongs):
            addInfoView(
                title: "Status",
                value: String(localized: "Comparing library..."),
                description: String(localized: "Checking which songs you already have so duplicates can be skipped."),
            )
            addInfoView(
                title: "Total Songs",
                value: "\(totalSongs)",
                description: String(localized: "The total number of tracks offered by the sender."),
            )
            addInfoView(
                title: "Missing",
                value: "\(missingSongs)",
                description: String(localized: "Only these songs still need to be downloaded on this device."),
            )

        case let .downloading(current, total, title):
            addInfoView(
                title: "Status",
                value: String(localized: "Downloading..."),
                description: String(localized: "Receiving audio files from the sender over your local network."),
            )
            addInfoView(
                title: "Progress",
                value: "\(current) / \(max(total, 1))",
                description: String(localized: "Downloaded songs out of the full transfer queue."),
            )
            addInfoView(
                title: "Current",
                value: title,
                description: String(localized: "The track that is currently being downloaded right now."),
            )

        case let .importing(current, total):
            addInfoView(
                title: "Status",
                value: String(localized: "Importing..."),
                description: String(localized: "Writing finished downloads into your local library database."),
            )
            addInfoView(
                title: "Progress",
                value: "\(current) / \(max(total, 1))",
                description: String(localized: "Imported songs out of the downloaded files that were received."),
            )

        case let .complete(imported, skipped, failed):
            addInfoView(
                title: "Status",
                value: String(localized: "Complete"),
                description: String(localized: "The transfer finished and the results are summarized below."),
            )
            addInfoView(
                title: "Imported",
                value: "\(imported)",
                description: String(localized: "Songs that were added to your library successfully."),
            )
            addInfoView(
                title: "Skipped",
                value: "\(skipped) \(String(localized: "already existed"))",
                description: String(localized: "These tracks were already in your library, so they were left untouched."),
            )
            addInfoView(
                title: "Failed",
                value: "\(failed)",
                description: String(localized: "Files that could not be downloaded or imported cleanly."),
            )

            addSectionHeader("Actions")
            addDoneActionRow()

        case let .interrupted(message):
            addInfoView(
                title: "Status",
                value: String(localized: "Interrupted"),
                description: String(localized: "The transfer stopped early, but any finished work was preserved."),
            )
            addInfoView(
                title: "Message",
                value: message,
                description: String(localized: "A few extra details about what interrupted the transfer."),
            )

            addSectionHeader("Actions")
            addDoneActionRow()
        }
    }
}

private extension SyncTransferProgressViewController {
    func startTransfer() {
        transferTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            var offeredCount = 0
            var missingEntries: [SyncManifestEntry] = []
            var downloadedURLs: [URL] = []
            do {
                phase = .fetchingManifest
                refreshUI()

                AppLog.info(self, "startTransfer fetchManifest endpoint=\(endpoint.displayString)")
                let manifest = try await session.fetchManifest(
                    endpoint: endpoint,
                    token: token,
                )
                AppLog.info(self, "startTransfer manifest entries=\(manifest.entries.count) session=\(manifest.session != nil)")
                offeredCount = manifest.entries.count
                missingEntries = await session.missingEntries(in: manifest)

                phase = .comparing(
                    totalSongs: manifest.entries.count,
                    missingSongs: missingEntries.count,
                )
                refreshUI()

                guard !missingEntries.isEmpty else {
                    AppLog.info(self, "startTransfer allTracksExist, nothing to import")
                    session.stopReceiver()
                    presentOKAlert(
                        title: "Nothing to Import",
                        message: String(localized: "All songs are already in your library."),
                    ) { [weak self] in
                        self?.navigationController?.popViewController(animated: true)
                    }
                    await session.reportTransferCompletion(
                        endpoint: endpoint,
                        token: token,
                        alreadyInLibraryTrackCount: offeredCount,
                    )
                    return
                }

                downloadedURLs = try await session.downloadEntries(
                    endpoint: endpoint,
                    token: token,
                    entries: missingEntries,
                    progress: { [weak self] current, total, entry in
                        guard let self else {
                            return
                        }
                        phase = .downloading(
                            current: current,
                            total: total,
                            title: "\(entry.artistName) - \(entry.title)",
                        )
                        maybeRefreshProgressUI()
                    },
                )
                AppLog.info(self, "startTransfer downloadPhase done downloaded=\(downloadedURLs.count)/\(missingEntries.count)")

                await importAndComplete(
                    downloadedURLs: downloadedURLs,
                    offeredCount: offeredCount,
                    requestedCount: missingEntries.count,
                    logCompletion: true,
                )
                await session.reportTransferCompletion(
                    endpoint: endpoint,
                    token: token,
                    alreadyInLibraryTrackCount: offeredCount - missingEntries.count,
                )
            } catch let error as SyncTransferSession.PartialDownloadError {
                AppLog.warning(self, "startTransfer partialDownload urls=\(error.downloadedURLs.count)")
                await finishInterruptedTransfer(
                    downloadedURLs: error.downloadedURLs,
                    offeredCount: offeredCount,
                    expectedEntries: missingEntries.count,
                    message: Self.interruptedMessage,
                )
            } catch is CancellationError {
                AppLog.warning(self, "startTransfer cancelled downloaded=\(downloadedURLs.count)")
                await finishInterruptedTransfer(
                    downloadedURLs: downloadedURLs,
                    offeredCount: offeredCount,
                    expectedEntries: missingEntries.count,
                    message: Self.interruptedMessage,
                )
            } catch {
                AppLog.error(self, "startTransfer failed: \(error.localizedDescription)")
                await finishInterruptedTransfer(
                    downloadedURLs: downloadedURLs,
                    offeredCount: offeredCount,
                    expectedEntries: missingEntries.count,
                    message: error.localizedDescription,
                )
            }
        }
    }

    static var interruptedMessage: String {
        String(localized: "Transfer was interrupted. Imported the files that finished downloading.")
    }

    func handleBackgroundInterruption() {
        transferTask?.cancel()
    }

    func maybeRefreshProgressUI() {
        let now = Date()
        guard now.timeIntervalSince(lastProgressRefreshDate) > 0.1 else {
            return
        }
        lastProgressRefreshDate = now
        refreshUI()
    }

    func importAndComplete(
        downloadedURLs: [URL],
        offeredCount: Int,
        requestedCount: Int,
        logCompletion: Bool = false,
    ) async {
        phase = .importing(current: 0, total: downloadedURLs.count)
        refreshUI()

        let importResult = await session.importDownloadedFiles(
            downloadedURLs,
            progress: { [weak self] current, total in
                guard let self else {
                    return
                }
                phase = .importing(current: current, total: total)
                refreshUI()
            },
        )

        let summary = SyncReceiveSummary(
            offeredCount: offeredCount,
            requestedCount: requestedCount,
            downloadedCount: downloadedURLs.count,
            importResult: importResult,
        )
        if logCompletion {
            AppLog.info(
                self,
                "startTransfer complete imported=\(importResult.succeeded) duplicates=\(importResult.duplicates) errors=\(importResult.errors) noMetadata=\(importResult.noMetadata) alreadyInLibrary=\(offeredCount - requestedCount) skipped=\(summary.skipped) failed=\(summary.failed)",
            )
        }
        session.stopReceiver()
        phase = .complete(
            imported: summary.imported,
            skipped: summary.skipped,
            failed: summary.failed,
        )
        refreshUI()
    }

    func finishInterruptedTransfer(
        downloadedURLs: [URL],
        offeredCount: Int,
        expectedEntries: Int,
        message: String,
    ) async {
        guard !downloadedURLs.isEmpty else {
            session.stopReceiver()
            phase = .interrupted(message)
            refreshUI()
            return
        }
        await importAndComplete(
            downloadedURLs: downloadedURLs,
            offeredCount: offeredCount,
            requestedCount: expectedEntries,
        )
    }
}
