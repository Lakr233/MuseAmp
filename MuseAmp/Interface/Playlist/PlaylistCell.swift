//
//  PlaylistCell.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import LRUCache
import MuseAmpDatabaseKit
import UIKit

final class PlaylistCell: AmMediaCell {
    private static let renderedArtworkCache = LRUCache<String, UIImage>(countLimit: 256)

    private var representedPlaylistID: UUID?
    private var representedArtworkKey: String?
    private var hasLoadedArtwork = false
    private var coverTask: Task<Void, Never>?
    private let artworkSideLength: CGFloat = 44
    private let highlightView = CellTintHighlightView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        highlightView.install(in: contentView)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func configure(
        with playlist: Playlist,
        subtitle: String?,
        apiClient: APIClient?,
        artworkCache: PlaylistCoverArtworkCache?,
        paths: LibraryPaths? = nil,
    ) {
        let artworkKey = artworkKey(for: playlist, sideLength: artworkSideLength, scale: UIScreen.main.scale)
        let shouldPreserveArtwork = representedPlaylistID == playlist.id
            && representedArtworkKey == artworkKey
            && hasLoadedArtwork

        representedPlaylistID = playlist.id
        representedArtworkKey = artworkKey
        super.configure(
            content: MediaRowContent(
                title: playlist.name,
                subtitle: subtitle,
                placeholderIcon: "music.note.list",
            ),
        )

        loadCoverArtwork(
            for: playlist,
            artworkKey: artworkKey,
            shouldPreserve: shouldPreserveArtwork,
            apiClient: apiClient,
            artworkCache: artworkCache,
            paths: paths,
        )
    }

    func configureSearch(
        with playlist: Playlist,
        query: String,
        matchingSongNames: [String],
        fallbackSubtitle: String? = nil,
        apiClient: APIClient?,
        artworkCache: PlaylistCoverArtworkCache?,
        paths: LibraryPaths? = nil,
    ) {
        let matchedSubtitle: String? = if !matchingSongNames.isEmpty {
            if matchingSongNames.count > 3 {
                "\(matchingSongNames.prefix(3).joined(separator: ", ")) + \(matchingSongNames.count - 3)"
            } else {
                matchingSongNames.prefix(3).joined(separator: ", ")
            }
        } else {
            nil
        }

        configure(
            with: playlist,
            subtitle: matchedSubtitle ?? fallbackSubtitle,
            apiClient: apiClient,
            artworkCache: artworkCache,
            paths: paths,
        )
        applySearchHighlight(
            title: playlist.name,
            subtitle: matchedSubtitle,
            query: query,
            subtitleColor: .secondaryLabel,
        )
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        highlightView.setHighlighted(highlighted)
    }

    override func prepareForReuse() {
        highlightView.reset()
        coverTask?.cancel()
        coverTask = nil
        representedPlaylistID = nil
        representedArtworkKey = nil
        hasLoadedArtwork = false
        super.prepareForReuse()
    }

    // MARK: - Artwork

    private func loadCoverArtwork(
        for playlist: Playlist,
        artworkKey: String,
        shouldPreserve: Bool,
        apiClient: APIClient?,
        artworkCache: PlaylistCoverArtworkCache?,
        paths: LibraryPaths?,
    ) {
        coverTask?.cancel()
        coverTask = nil

        if let coverData = playlist.coverImageData, let image = UIImage(data: coverData) {
            Self.renderedArtworkCache.setValue(image, forKey: artworkKey)
            hasLoadedArtwork = true
            setArtworkImage(image)
            return
        }

        guard !playlist.songs.isEmpty else {
            representedArtworkKey = nil
            hasLoadedArtwork = false
            resetArtwork()
            return
        }

        if shouldPreserve {
            return
        }

        if let cachedImage = Self.renderedArtworkCache.value(forKey: artworkKey) {
            hasLoadedArtwork = true
            setArtworkImage(cachedImage)
            return
        }

        hasLoadedArtwork = false
        resetArtwork()
        let apiBaseURL = apiClient?.baseURL
        let sideLength = artworkSideLength
        let scale = UIScreen.main.scale
        coverTask = Task { @MainActor [weak self, playlist, apiBaseURL, artworkKey, paths] in
            guard let artworkCache else { return }
            let image = await artworkCache.cachedOrRenderedImage(
                for: playlist,
                sideLength: sideLength,
                scale: scale,
                paths: paths,
                apiBaseURL: apiBaseURL,
            )

            guard !Task.isCancelled,
                  self?.representedPlaylistID == playlist.id,
                  self?.representedArtworkKey == artworkKey
            else { return }
            Self.renderedArtworkCache.setValue(image, forKey: artworkKey)
            self?.setArtworkImage(image)
            self?.hasLoadedArtwork = true
        }
    }

    private func artworkKey(for playlist: Playlist, sideLength: CGFloat, scale: CGFloat) -> String {
        let sidePixels = max(Int((sideLength * scale).rounded()), 1)
        let timestamp = Int((playlist.updatedAt.timeIntervalSince1970 * 1000).rounded())
        if playlist.coverImageData != nil {
            return "custom-\(playlist.id.uuidString)-\(timestamp)-\(sidePixels)"
        }
        return "generated-\(playlist.id.uuidString)-\(timestamp)-\(playlist.songs.count)-\(sidePixels)"
    }
}
