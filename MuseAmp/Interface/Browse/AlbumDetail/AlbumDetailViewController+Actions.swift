//
//  AlbumDetailViewController+Actions.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

extension AlbumDetailViewController {
    func saveToLibrary() {
        guard !tracks.isEmpty else { return }

        let requests = tracks.map { $0.downloadRequest(albumID: album.id, apiClient: environment.apiClient) }
        let result = environment.downloadManager.submitRequests(requests)
        DownloadSubmissionFeedbackPresenter.present(result)
    }

    func saveTrackToLibrary(_ track: CatalogSong) {
        let request = track.downloadRequest(albumID: album.id, apiClient: environment.apiClient)
        let result = environment.downloadManager.submitRequests([request])
        DownloadSubmissionFeedbackPresenter.present(result)
    }
}
