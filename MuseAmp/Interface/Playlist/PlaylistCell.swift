//
//  PlaylistCell.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

final class PlaylistCell: AmMediaCell {
    private var representedPlaylistID: UUID?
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
        representedPlaylistID = playlist.id
        super.configure(
            content: MediaRowContent(
                title: playlist.name,
                subtitle: subtitle,
                placeholderIcon: "music.note.list",
            ),
        )

        loadCoverArtwork(
            for: playlist,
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
        super.prepareForReuse()
    }

    // MARK: - Artwork

    private func loadCoverArtwork(
        for playlist: Playlist,
        apiClient: APIClient?,
        artworkCache: PlaylistCoverArtworkCache?,
        paths: LibraryPaths?,
    ) {
        coverTask?.cancel()
        coverTask = nil

        if let coverData = playlist.coverImageData, let image = UIImage(data: coverData) {
            setArtworkImage(image)
            return
        }

        guard !playlist.songs.isEmpty, let artworkCache else {
            resetArtwork()
            return
        }

        // The last known cover shows at once. It is always checked again,
        // because the songs' artwork can change without the playlist changing.
        let sideLength = artworkSideLength
        let scale = UIScreen.main.scale
        let latestImage = artworkCache.latestImage(for: playlist, sideLength: sideLength, scale: scale)
        if let latestImage {
            setArtworkImage(latestImage)
        } else {
            resetArtwork()
        }

        let apiBaseURL = apiClient?.baseURL
        coverTask = Task { @MainActor [weak self, playlist] in
            let image = await artworkCache.cachedOrRenderedImage(
                for: playlist,
                sideLength: sideLength,
                scale: scale,
                paths: paths,
                apiBaseURL: apiBaseURL,
            )
            guard !Task.isCancelled, let self, representedPlaylistID == playlist.id, image !== latestImage else {
                return
            }
            if let image {
                setArtworkImage(image)
            } else {
                resetArtwork()
            }
        }
    }
}
