//
//  AudioImportPresenter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import UIKit
import UniformTypeIdentifiers

@MainActor
final class AudioImportPresenter: NSObject {
    private weak var viewController: UIViewController?
    private let importer: AudioFileImporter

    init(viewController: UIViewController, importer: AudioFileImporter) {
        self.viewController = viewController
        self.importer = importer
    }

    func presentPicker() {
        guard let viewController else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.audio, .folder])
        picker.allowsMultipleSelection = true
        picker.delegate = self
        viewController.presentOnTop(picker, animated: true)
    }

    /// Imports the files with progress, then says what came in.
    /// `onImported` gets the result first (a drop on a playlist adds the
    /// songs) and returns whether the summary still shows.
    static func presentImport(
        on viewController: UIViewController,
        importer: AudioFileImporter,
        urls: [URL],
        afterImport: (@MainActor () -> Void)? = nil,
        onImported: (@MainActor (AudioImportResult) -> Bool)? = nil,
    ) {
        guard !urls.isEmpty else { return }
        ProgressActionPresenter.runWithProgress(
            on: viewController,
            title: String(localized: "Importing"),
            message: String(localized: "Reading audio files..."),
            action: { updateMessage in
                let result = await importer.importFiles(urls: urls) { current, total in
                    updateMessage(String(localized: "Importing \(current) / \(total)..."))
                }
                afterImport?()
                return result
            },
            onSuccess: { [weak viewController] result in
                guard onImported?(result) ?? true, let viewController else { return }
                showImportResult(result, on: viewController)
            },
        )
    }

    private static func showImportResult(_ result: AudioImportResult, on viewController: UIViewController) {
        var lines: [String] = []
        if result.succeeded > 0 {
            lines.append(String(localized: "\(result.succeeded) song(s) imported."))
        }
        if result.duplicates > 0 {
            lines.append(String(localized: "\(result.duplicates) duplicate(s) skipped."))
        }
        if result.noMetadata > 0 {
            lines.append(String(localized: "\(result.noMetadata) file(s) had no metadata."))
        }
        if result.errors > 0 {
            lines.append(String(localized: "\(result.errors) file(s) failed."))
        }
        ConfirmationAlertPresenter.presentNotice(
            on: viewController,
            title: String(localized: "Import Complete"),
            message: lines.joined(separator: "\n"),
        )
    }
}

extension AudioImportPresenter: UIDocumentPickerDelegate {
    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let viewController else { return }
        Self.presentImport(on: viewController, importer: importer, urls: urls)
    }
}
