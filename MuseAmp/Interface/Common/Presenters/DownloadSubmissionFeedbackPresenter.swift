//
//  DownloadSubmissionFeedbackPresenter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import SPIndicator
import UIKit

enum DownloadSubmissionFeedbackPresenter {
    /// Download All has songs to look up on the server before they can be
    /// queued; the usual toast follows once they are. A drop on a playlist
    /// shows it too, under its own title, while its lists are read.
    static func presentPreparing(title: String = String(localized: "Download All Songs")) {
        SPIndicator.present(
            title: title,
            message: String(localized: "Preparing…"),
            preset: .spin(.medium),
        )
    }

    static func present(_ result: DownloadManager.SubmitResult) {
        var parts: [String] = []
        if result.queued > 0 {
            parts.append(String(localized: "\(result.queued) tracks queued"))
        }
        if result.skipped > 0 {
            parts.append(String(localized: "\(result.skipped) already downloaded"))
        }

        let message = parts.isEmpty
            ? String(localized: "No tracks to download.")
            : parts.joined(separator: "\n")
        SPIndicator.present(
            title: String(localized: "Download"),
            message: message,
            preset: .done,
        )
    }
}
