//
//  SongExportPresenter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AlertController
import MuseAmpDatabaseKit
import UIKit

final class SongExportPresenter {
    private weak var viewController: UIViewController?
    private let lyricsStore: LyricsCacheStore?
    private let locations: LibraryPaths?
    private let apiClient: APIClient?
    private let libraryDatabase: MusicLibraryDatabase?

    init(
        viewController: UIViewController?,
        lyricsStore: LyricsCacheStore? = nil,
        locations: LibraryPaths? = nil,
        apiClient: APIClient? = nil,
        libraryDatabase: MusicLibraryDatabase? = nil,
    ) {
        self.viewController = viewController
        self.lyricsStore = lyricsStore
        self.locations = locations
        self.apiClient = apiClient
        self.libraryDatabase = libraryDatabase
    }

    func present(
        items: [SongExportItem],
        barButtonItem: UIBarButtonItem? = nil,
        sourceView: UIView? = nil,
        sourceRect: CGRect? = nil,
    ) {
        runExport(
            items: items,
            progressMessage: String(localized: "Preparing files..."),
            failureLabel: "prepareBatch",
            work: { progress -> PreparedTransferBatch? in
                guard let builder = self.makePreparedTrackBuilder() else {
                    return nil
                }
                return try await builder.prepareBatch(
                    deviceName: UIDevice.current.name,
                    items: items,
                    progress: progress,
                )
            },
            onComplete: { batch, viewController in
                guard let batch else {
                    self.presentExportError(
                        from: viewController,
                        message: String(localized: "Export is not available because the local library services are not ready."),
                    )
                    return
                }
                let presentShare = {
                    self.presentShareSheet(
                        urls: batch.preparedURLs,
                        cleanupDirectoryURL: batch.cleanupDirectoryURL,
                        from: viewController,
                        barButtonItem: barButtonItem,
                        sourceView: sourceView,
                        sourceRect: sourceRect,
                    )
                }
                guard batch.skippedItems.isEmpty else {
                    self.presentSkippedNotice(
                        skippedItems: batch.skippedItems,
                        totalCount: items.count,
                        from: viewController,
                        onContinue: presentShare,
                    )
                    return
                }
                presentShare()
            },
        )
    }

    func presentLyricsExport(
        items: [SongExportItem],
        barButtonItem: UIBarButtonItem? = nil,
        sourceView: UIView? = nil,
        sourceRect: CGRect? = nil,
    ) {
        runExport(
            items: items,
            progressMessage: String(localized: "Extracting lyrics..."),
            failureLabel: "prepareLyricsFiles",
            work: { progress -> LyricsExportResult in
                try await self.prepareLyricsFiles(items: items, progress: progress)
            },
            onComplete: { result, viewController in
                guard !result.urls.isEmpty else {
                    self.cleanupExportDirectory(result.cleanupDirectory)
                    self.presentExportError(
                        from: viewController,
                        message: String(localized: "No lyrics available for the selected songs."),
                    )
                    return
                }
                self.presentShareSheet(
                    urls: result.urls,
                    cleanupDirectoryURL: result.cleanupDirectory,
                    from: viewController,
                    barButtonItem: barButtonItem,
                    sourceView: sourceView,
                    sourceRect: sourceRect,
                )
            },
        )
    }
}

extension SongExportPresenter {
    struct LyricsExportResult {
        let urls: [URL]
        let cleanupDirectory: URL
    }

    func prepareLyricsFiles(
        items: [SongExportItem],
        progress: (@MainActor (_ current: Int, _ total: Int) -> Void)?,
    ) async throws -> LyricsExportResult {
        let cleanupDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("am-lyrics-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: cleanupDir, withIntermediateDirectories: true)

        var urls: [URL] = []
        var usedNames = Set<String>()

        for (index, item) in items.enumerated() {
            progress?(index + 1, items.count)

            var lyrics = lyricsStore?
                .lyrics(for: item.trackID)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty
            if lyrics == nil {
                lyrics = await EmbeddedLyricsReader.lyrics(fromFileAt: item.sourceURL)
            }
            guard let lyrics, !lyrics.isEmpty else { continue }

            let baseName = SyncPreparedTrackBuilder.fileSystemSafeBaseName(
                item.preferredFileBaseName,
                fallback: item.trackID,
            )
            var fileName = "\(baseName).lrc"
            var suffix = 2
            while usedNames.contains(fileName.lowercased()) {
                fileName = "\(baseName) \(suffix).lrc"
                suffix += 1
            }
            usedNames.insert(fileName.lowercased())

            let fileURL = cleanupDir.appendingPathComponent(fileName)
            try lyrics.write(to: fileURL, atomically: true, encoding: .utf8)
            urls.append(fileURL)
        }

        return LyricsExportResult(urls: urls, cleanupDirectory: cleanupDir)
    }
}

private extension SongExportPresenter {
    func runExport<T>(
        items: [SongExportItem],
        progressMessage: String,
        failureLabel: String,
        work: @escaping (@escaping @Sendable @MainActor (_ current: Int, _ total: Int) -> Void) async throws -> T,
        onComplete: @escaping (T, UIViewController) -> Void,
    ) {
        guard let viewController, !items.isEmpty else { return }

        let progressAlert = AlertProgressIndicatorViewController(
            title: "Preparing",
            message: .init(progressMessage),
        )
        viewController.presentOnTop(progressAlert, animated: true) { [weak viewController] in
            Task { @MainActor in
                guard let viewController else { return }

                do {
                    let result = try await work { current, total in
                        progressAlert.progressContext.purpose(
                            message: "\(current) / \(max(total, 1))",
                        )
                    }
                    progressAlert.dismiss(animated: true) {
                        onComplete(result, viewController)
                    }
                } catch {
                    AppLog.error("SongExportPresenter", "\(failureLabel) failed: \(error.localizedDescription)")
                    progressAlert.dismiss(animated: true) {
                        self.presentExportError(
                            from: viewController,
                            message: error.localizedDescription,
                        )
                    }
                }
            }
        }
    }

    func makePreparedTrackBuilder() -> SyncPreparedTrackBuilder? {
        guard let lyricsStore,
              let locations,
              let apiClient
        else {
            return nil
        }
        return SyncPreparedTrackBuilder(
            paths: locations,
            lyricsCacheStore: lyricsStore,
            apiClient: apiClient,
        )
    }

    func presentSkippedNotice(
        skippedItems: [PreparedTransferSkippedItem],
        totalCount: Int,
        from viewController: UIViewController,
        onContinue: @escaping () -> Void,
    ) {
        let alert = AlertViewController(
            title: "Some Songs Skipped",
            message: .init(String(
                format: skippedItems.areAllSourcesUnreadable
                    ? String(localized: "%1$lld of %2$lld songs could not be read and won't be included.")
                    : String(localized: "%1$lld of %2$lld songs could not be prepared and won't be included."),
                skippedItems.count,
                totalCount,
            )),
        ) { [weak viewController, libraryDatabase] context in
            context.addAction(title: "View Skipped Songs") {
                context.dispose {
                    guard let viewController else { return }
                    let listController = SkippedSongsViewController(
                        items: skippedItems,
                        libraryDatabase: libraryDatabase,
                    )
                    listController.onDismiss = onContinue
                    let navigationController = UINavigationController(rootViewController: listController)
                    navigationController.modalPresentationStyle = .formSheet
                    viewController.presentOnTop(navigationController, animated: true)
                }
            }
            context.addAction(title: "Continue", attribute: .accent) {
                context.dispose {
                    onContinue()
                }
            }
        }
        viewController.presentOnTop(alert, animated: true)
    }

    func presentExportError(from viewController: UIViewController, message: String) {
        ConfirmationAlertPresenter.presentNotice(
            on: viewController,
            title: String(localized: "Export Failed"),
            message: message,
        )
    }

    func presentShareSheet(
        urls: [URL],
        cleanupDirectoryURL: URL?,
        from viewController: UIViewController,
        barButtonItem: UIBarButtonItem?,
        sourceView: UIView?,
        sourceRect: CGRect?,
    ) {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            self.cleanupExportDirectory(cleanupDirectoryURL)
        }

        if let popover = controller.popoverPresentationController {
            if let barButtonItem {
                popover.barButtonItem = barButtonItem
            } else if let resolvedSourceView = sourceView ?? viewController.view {
                popover.sourceView = resolvedSourceView
                popover.sourceRect = sourceRect ?? resolvedSourceView.bounds
            }
        }

        viewController.presentOnTop(controller, animated: true)
    }

    func cleanupExportDirectory(_ cleanupDirectoryURL: URL?) {
        guard let cleanupDirectoryURL else { return }
        do {
            try FileManager.default.removeItem(at: cleanupDirectoryURL)
        } catch {
            AppLog.error("SongExportPresenter", "Failed to remove export temp dir error=\(error.localizedDescription)")
        }
    }
}
