//
//  SongExportItem.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpDatabaseKit

nonisolated struct SongExportItem {
    let sourceURL: URL
    let preferredFileBaseName: String
    let trackID: String
    let albumID: String?
    let artworkURL: URL?
    let title: String
    let artistName: String
    let albumName: String?

    init(
        sourceURL: URL,
        artistName: String,
        title: String,
        trackID: String,
        albumID: String? = nil,
        albumName: String? = nil,
        artworkURL: URL? = nil,
    ) {
        self.sourceURL = sourceURL
        self.trackID = trackID
        self.albumID = albumID
        self.artworkURL = artworkURL
        self.title = title
        self.artistName = artistName
        self.albumName = albumName
        preferredFileBaseName = [sanitizeDisplayFileName(artistName), sanitizeDisplayFileName(title)]
            .filter { !$0.isEmpty }
            .joined(separator: " - ")
            .nilIfEmpty ?? sanitizeDisplayFileName(sourceURL.deletingPathExtension().lastPathComponent, fallback: "Unknown")
    }
}
