//
//  ImageQuickLookPreviewPresenter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import LRUCache
import MuseAmpDatabaseKit
import QuickLook
import UIKit

final class ImageQuickLookPreviewPresenter: NSObject {
    private weak var viewController: UIViewController?
    private var previewItemURL: URL?
    private var ownedPreviewItemURL: URL?

    init(viewController: UIViewController?) {
        self.viewController = viewController
    }

    deinit {
        guard let ownedPreviewItemURL else { return }
        try? FileManager.default.removeItem(at: ownedPreviewItemURL)
    }

    func present(
        image: UIImage,
        fileName: String,
        preferredExtension: String = "jpg",
    ) {
        guard let viewController else { return }
        let baseName = sanitizeDisplayFileName(fileName, fallback: "Preview")
        guard let previewURL = writePreviewFile(
            image: image,
            baseName: baseName,
            preferredExtension: preferredExtension,
        ) else {
            return
        }

        if let previousURL = ownedPreviewItemURL, previousURL != previewURL {
            try? FileManager.default.removeItem(at: previousURL)
        }
        ownedPreviewItemURL = previewURL
        presentPreviewController(url: previewURL, from: viewController)
    }

    func present(
        image: UIImage,
        sourceURL: URL,
        from presentingViewController: UIViewController,
        cache: LRUCache<String, URL>,
    ) {
        let previewURL: URL
        let cacheKey = ArtworkImageSource.cacheKey(for: sourceURL)
        if let cached = cache.value(forKey: cacheKey),
           FileManager.default.fileExists(atPath: cached.path)
        {
            previewURL = cached
        } else {
            guard let written = writePreviewFile(
                image: image,
                baseName: "am-preview",
                preferredExtension: sourceURL.pathExtension,
            ) else {
                return
            }
            cache.setValue(written, forKey: cacheKey)
            previewURL = written
        }

        presentPreviewController(url: previewURL, from: presentingViewController)
    }
}

private extension ImageQuickLookPreviewPresenter {
    func presentPreviewController(url: URL, from presentingViewController: UIViewController) {
        previewItemURL = url
        let previewController = QLPreviewController()
        previewController.dataSource = self
        presentingViewController.presentOnTop(previewController, animated: true)
    }

    func writePreviewFile(
        image: UIImage,
        baseName: String,
        preferredExtension: String,
    ) -> URL? {
        let fileExtension = preferredExtension.isEmpty ? "jpg" : preferredExtension
        let previewURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(baseName)-\(UUID().uuidString).\(fileExtension)")

        let data: Data? = if fileExtension.lowercased() == "png" {
            image.pngData()
        } else {
            image.jpegData(compressionQuality: 0.98)
        }

        guard let data else {
            AppLog.warning(self, "makePreviewFileURL no image data generated")
            return nil
        }

        do {
            try data.write(to: previewURL, options: .atomic)
            return previewURL
        } catch {
            AppLog.error(self, "makePreviewFileURL write failed error=\(error.localizedDescription)")
            return nil
        }
    }
}

extension ImageQuickLookPreviewPresenter: QLPreviewControllerDataSource {
    func numberOfPreviewItems(in _: QLPreviewController) -> Int {
        previewItemURL == nil ? 0 : 1
    }

    func previewController(_: QLPreviewController, previewItemAt _: Int) -> QLPreviewItem {
        previewItemURL! as NSURL
    }
}
