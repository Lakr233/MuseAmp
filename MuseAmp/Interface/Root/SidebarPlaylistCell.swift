//
//  SidebarPlaylistCell.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

final class SidebarPlaylistCell: UICollectionViewListCell {
    private static let coverSize = CGSize(width: 28, height: 28)

    private var representedPlaylistID: UUID?
    private var coverTask: Task<Void, Never>?
    private var customCover: (data: Data, image: UIImage)?

    override func prepareForReuse() {
        super.prepareForReuse()
        coverTask?.cancel()
        coverTask = nil
        representedPlaylistID = nil
    }

    func configure(with playlist: Playlist?, environment: AppEnvironment) {
        coverTask?.cancel()
        coverTask = nil
        representedPlaylistID = playlist?.id

        var content = UIListContentConfiguration.sidebarCell()
        content.text = playlist?.name ?? String(localized: "Playlist")
        content.imageProperties.maximumSize = Self.coverSize
        content.imageProperties.reservedLayoutSize = Self.coverSize
        content.imageProperties.cornerRadius = 4

        if let coverImage = customCoverImage(for: playlist) {
            content.image = coverImage
            contentConfiguration = content
            return
        }
        guard let playlist, !playlist.songs.isEmpty else {
            content.image = .avatar
            contentConfiguration = content
            return
        }

        let cache = environment.playlistCoverArtworkCache
        let scale = UIScreen.main.scale
        let sideLength = Self.coverSize.width
        let latestImage = cache.latestImage(for: playlist, sideLength: sideLength, scale: scale)
        content.image = latestImage ?? .avatar
        contentConfiguration = content

        let paths = environment.paths
        let apiBaseURL = environment.apiClient.baseURL
        coverTask = Task { @MainActor [weak self, playlist] in
            let image = await cache.cachedOrRenderedImage(
                for: playlist,
                sideLength: sideLength,
                scale: scale,
                paths: paths,
                apiBaseURL: apiBaseURL,
            )
            guard !Task.isCancelled, let self, representedPlaylistID == playlist.id, image !== latestImage else {
                return
            }
            showCover(image ?? .avatar)
        }
    }

    private func showCover(_ image: UIImage) {
        guard var content = contentConfiguration as? UIListContentConfiguration else { return }
        content.image = image
        contentConfiguration = content
    }

    /// The cover cropped to a square. A list cell only scales an image down
    /// to fit, so a wide picture would come out as a strip.
    private func customCoverImage(for playlist: Playlist?) -> UIImage? {
        guard let data = playlist?.coverImageData else { return nil }
        if let customCover, customCover.data == data {
            return customCover.image
        }
        guard let source = UIImage(data: data), source.size.width > 0, source.size.height > 0 else { return nil }
        let size = Self.coverSize
        let scale = max(size.width / source.size.width, size.height / source.size.height)
        let drawSize = CGSize(width: source.size.width * scale, height: source.size.height * scale)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            source.draw(in: CGRect(
                x: (size.width - drawSize.width) / 2,
                y: (size.height - drawSize.height) / 2,
                width: drawSize.width,
                height: drawSize.height,
            ))
        }
        customCover = (data, image)
        return image
    }
}
