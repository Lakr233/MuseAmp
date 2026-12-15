//
//  LyricsReloadPresenter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/13.
//

import UIKit

@MainActor
enum LyricsReloadPresenter {
    static func reloadLyrics(
        for trackID: String,
        title: String?,
        using reloadService: LyricsReloadService,
        on viewController: UIViewController,
    ) {
        let message = title ?? String(localized: "Fetching lyrics…")
        ProgressActionPresenter.run(
            on: viewController,
            title: String(localized: "Reloading Lyrics"),
            message: message,
            action: {
                _ = try await reloadService.reloadLyrics(for: trackID)
            },
            onSuccess: { _ in },
            onFailure: { [weak viewController] error in
                guard let viewController else { return }
                ConfirmationAlertPresenter.presentNotice(
                    on: viewController,
                    title: String(localized: "Failed to Reload Lyrics"),
                    message: error.localizedDescription,
                )
            },
        )
    }
}
