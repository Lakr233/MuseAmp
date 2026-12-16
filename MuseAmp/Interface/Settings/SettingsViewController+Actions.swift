//
//  SettingsViewController+Actions.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AlertController
import ConfigurableKit
import Kingfisher
import MuseAmpDatabaseKit
import UIKit

extension SettingsViewController {
    func makePrivacyPolicyObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "lock.shield",
            title: "Privacy Policy",
            explain: "How Muse Amp handles server settings, local music files, transfers, and on-device data.",
            ephemeralAnnotation: .page {
                TextViewerController(
                    title: String(localized: "Privacy Policy"),
                    text: Self.aboutDocumentText(named: "PrivacyPolicy"),
                )
            },
        )
    }

    func makeOpenSourceLicensesObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "flag.filled.and.flag.crossed",
            title: "Open Source Licenses",
            explain: "Third-party libraries and their license terms.",
            ephemeralAnnotation: .page {
                TextViewerController(
                    title: String(localized: "Open Source Licenses"),
                    text: Self.aboutDocumentText(named: "OpenSourceLicenses"),
                )
            },
        )
    }

    func makeTransferObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "arrow.triangle.2.circlepath.circle",
            title: "Transfer Songs",
            explain: "Send or receive songs with another device on the same network.",
            ephemeralAnnotation: .page { [environment] in
                SyncRoleSelectionViewController(environment: environment)
            },
        )
    }

    @available(iOS 16.0, macCatalyst 17.0, *)
    func makeAppleMusicImportObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "music.note.house",
            title: "Import from Apple Music",
            explain: "Connect your Apple Music library and import playlists by matching songs against this library.",
            ephemeralAnnotation: .page { [environment] in
                AppleMusicImportViewController(environment: environment)
            },
        )
    }

    func makeClearPlayHistoryObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "clock.arrow.circlepath",
            title: "Clear Play History",
            explain: "Used to sort by Recently Played. Stored only on this device.",
            ephemeralAnnotation: .action { [weak self] _ in
                self?.confirmClearPlayHistory()
            },
        )
    }

    func confirmClearPlayHistory() {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Clear Play History?"),
            message: String(localized: "This removes your play history from this device, and Recently Played sorting goes back to the original order. This cannot be undone."),
            confirmTitle: String(localized: "Clear"),
        ) { [weak self] in
            self?.environment.playHistoryStore.clear()
            PlaybackFeedbackPresenter.presentPlayHistoryCleared()
        }
    }

    func makeRebuildDatabaseObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "arrow.triangle.2.circlepath",
            title: "Rebuild Database",
            explain: "Force-rescan all local audio files, re-extract artwork, and repair database mismatches.",
            ephemeralAnnotation: .action { [weak self] _ in
                self?.confirmRebuildDatabase()
            },
        )
    }

    func confirmRebuildDatabase() {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Rebuild Database"),
            message: String(localized: "This will rescan all local audio files, re-extract artwork, and rebuild the library database. Unreadable files will be removed."),
            confirmTitle: String(localized: "Rebuild"),
        ) { [weak self] in
            self?.rebuildDatabase()
        }
    }

    func makeRebuildAllLyricsIndexObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "text.quote",
            title: "Rebuild All Lyrics Index",
            explain: "List every song, fetch its lyrics again, and rewrite the lyrics index. Songs whose lyrics can't be fetched keep the lyrics they have.",
            ephemeralAnnotation: .action { [weak self] _ in
                self?.confirmRebuildAllLyricsIndex()
            },
        )
    }

    func confirmRebuildAllLyricsIndex() {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Rebuild All Lyrics Index"),
            message: String(localized: "List every song, fetch its lyrics again, and rewrite the lyrics index. Songs whose lyrics can't be fetched keep the lyrics they have."),
            confirmTitle: String(localized: "Rebuild"),
        ) { [weak self] in
            self?.rebuildAllLyricsIndex()
        }
    }

    func rebuildDatabase() {
        ProgressActionPresenter.runWithProgress(
            on: self,
            title: String(localized: "Rebuilding Database"),
            message: String(localized: "Scanning local files..."),
            action: { [env = environment] updateMessage in
                ImageCache.default.clearMemoryCache()
                await withCheckedContinuation { continuation in
                    ImageCache.default.clearDiskCache { continuation.resume() }
                }
                Self.removeOldAPICacheDirectory()

                return try await env.libraryDatabase.syncLibrary(forceArtwork: true) { current, total in
                    updateMessage(String(format: String(localized: "Processing %d/%d..."), current + 1, total))
                }
            },
            onSuccess: { [weak self] result in
                self?.presentRebuildResult(result)
            },
            onFailure: { [weak self] error in
                AppLog.error("SettingsViewController", "rebuildDatabase failed: \(error.localizedDescription)")
                guard let self else { return }
                ConfirmationAlertPresenter.presentNotice(
                    on: self,
                    title: String(localized: "Rebuild Failed"),
                    message: error.localizedDescription,
                )
            },
        )
    }

    func presentRebuildResult(_ result: MusicLibraryDatabase.SyncResult) {
        var message = String(
            format: String(localized: "Scanned %1$lld, updated %2$lld, removed %3$lld."),
            result.filesScanned, result.upserts, result.deletions,
        )
        if !result.removedInvalidFiles.isEmpty {
            message += "\n" + String(
                format: String(localized: "%lld unreadable files were detected and deleted."),
                result.removedInvalidFiles.count,
            )
        }
        let alert = AlertViewController(
            title: "Rebuild Complete",
            message: .init(message),
        ) { [weak self] context in
            if !result.removedInvalidFiles.isEmpty {
                context.addAction(title: "View Deleted Files") {
                    context.dispose {
                        self?.presentRemovedInvalidFiles(result.removedInvalidFiles)
                    }
                }
            }
            context.addAction(title: "OK", attribute: .accent) { context.dispose() }
        }
        present(alert, animated: true)
    }

    func presentRemovedInvalidFiles(_ removedFiles: [RemovedInvalidFile]) {
        let items = removedFiles.map { file in
            PreparedTransferSkippedItem(
                trackID: file.trackID ?? file.relativePath,
                title: file.title ?? URL(fileURLWithPath: file.relativePath).lastPathComponent,
                artistName: file.artistName ?? "",
                reason: file.reason,
            )
        }
        let listController = SkippedSongsViewController(
            items: items,
            libraryDatabase: nil,
            title: String(localized: "Deleted Files"),
        )
        let navigationController = UINavigationController(rootViewController: listController)
        navigationController.modalPresentationStyle = .formSheet
        present(navigationController, animated: true)
    }

    func rebuildAllLyricsIndex() {
        ProgressActionPresenter.runWithProgress(
            on: self,
            title: String(localized: "Rebuilding Lyrics Index"),
            message: String(localized: "Listing songs..."),
            action: { [env = environment] updateMessage in
                try await env.lyricsReloadService.rebuildAllLyricsIndex { current, total, trackTitle in
                    updateMessage(String(
                        format: String(localized: "Refreshing %d/%d...\n%@"),
                        current + 1, total, trackTitle,
                    ))
                }
            },
            onSuccess: { [weak self] result in
                guard let self else { return }
                ConfirmationAlertPresenter.presentNotice(
                    on: self,
                    title: String(localized: "Lyrics Rebuild Complete"),
                    message: String(
                        format: String(localized: "Processed %d, refreshed %d, failed %d"),
                        result.tracksProcessed, result.tracksSucceeded, result.tracksFailed,
                    ),
                )
            },
            onFailure: { [weak self] error in
                AppLog.error("SettingsViewController", "rebuildAllLyricsIndex failed: \(error.localizedDescription)")
                guard let self else { return }
                ConfirmationAlertPresenter.presentNotice(
                    on: self,
                    title: String(localized: "Lyrics Rebuild Failed"),
                    message: error.localizedDescription,
                )
            },
        )
    }

    private static func removeOldAPICacheDirectory() {
        guard let cachesURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let cacheDir = cachesURL.appendingPathComponent("APIResponseCache", isDirectory: true)
        guard FileManager.default.fileExists(atPath: cacheDir.path) else { return }
        do {
            try FileManager.default.removeItem(at: cacheDir)
            AppLog.info("SettingsViewController", "removed old APIResponseCache directory")
        } catch {
            AppLog.warning("SettingsViewController", "failed to remove APIResponseCache: \(error.localizedDescription)")
        }
    }

    /// The text without its first heading, which the page shows as its title.
    static func aboutDocumentText(named resourceName: String) -> String {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "md"),
              let content = try? String(contentsOf: url, encoding: .utf8)
        else {
            return String(localized: "Resource not found, please check your installation.")
        }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("# "), let titleEnd = text.firstIndex(of: "\n") else {
            return text
        }
        return text[titleEnd...].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
