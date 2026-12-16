//
//  AlbumDetailViewController+Artists.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import UIKit

/// The album's artists: the tappable artist in the header, Go to Artist in
/// the menus (UI 9) and "More by" under the songs (UI 7.1).
extension AlbumDetailViewController {
    static let moreByLimit = 6

    func openArtist(key: String) {
        guard let artist = model.state.album.artists.first(where: { $0.key == key }) else { return }
        menus.navigator.open(.artist(artist))
    }

    /// Go to Artist for the album: its owners, never a compilation label.
    func albumGoToArtist() -> UIMenuElement? {
        let resolved = model.state.album
        guard !resolved.isCompilation else { return nil }
        return ArtistMenuProvider.goToArtist(resolved.artists) { [weak self] artist in
            self?.menus.navigator.open(.artist(artist))
        }
    }

    /// Go to Artist for a song on the page, from its credits.
    func trackGoToArtist(for track: CatalogSong) -> UIMenuElement {
        ArtistMenuProvider.goToArtist(
            forTrackID: track.id,
            artistName: track.attributes.artistName,
            environment: environment,
        ) { [weak self] artist in
            self?.menus.navigator.open(.artist(artist))
        }
    }

    // MARK: - More by

    /// Reads the first owner's other albums when the owner changes, or
    /// always with `force` (the library changed). Not for compilations or
    /// an unknown artist.
    func refreshMoreBy(for resolved: ResolvedAlbum, force: Bool) {
        let owner = resolved.isCompilation ? nil : resolved.artists.first
        guard force || owner?.key != moreByArtist?.key else { return }
        moreByArtist = owner
        moreByReadToken += 1
        let token = moreByReadToken
        guard let owner else {
            applyMoreBy([])
            return
        }
        let resolver = environment.libraryResolver
        let albumID = resolved.albumID
        let titleKey = ArtistIdentity.key(for: resolved.title)
        Task { [weak self] in
            let artist = await resolver.storedArtist(for: owner)
            guard let self, token == moreByReadToken else { return }
            let others = artist.ownAlbums.filter { album in
                album.id != albumID && (titleKey.isEmpty || ArtistIdentity.key(for: album.title) != titleKey)
            }
            applyMoreBy(Array(others.prefix(Self.moreByLimit)))
        }
    }

    private func applyMoreBy(_ albums: [ResolvedArtistAlbum]) {
        guard albums != moreByAlbums else { return }
        let hadAlbums = !moreByAlbums.isEmpty
        moreByAlbums = albums
        guard dataSource != nil else { return }
        let reconfigure: [AlbumItem] = hadAlbums && !albums.isEmpty ? [.moreByTitle, .moreByShelf] : []
        applySnapshot(state: model.state, reconfiguring: reconfigure)
    }

    func moreByCell(for item: AlbumItem, at indexPath: IndexPath, in tableView: UITableView) -> UITableViewCell {
        let name = moreByArtist?.name ?? ""
        switch item {
        case .moreByTitle:
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: MediaSectionTitleCell.reuseID, for: indexPath,
            ) as? MediaSectionTitleCell else {
                return UITableViewCell()
            }
            cell.configure(
                title: String(localized: "More by \(name)"),
                showsShowAll: moreByArtist != nil,
                topSpacing: InterfaceStyle.Spacing.xSmall,
            )
            cell.onShowAll = { [weak self] in
                guard let self, let artist = moreByArtist else { return }
                menus.navigator.open(.artist(artist))
            }
            return cell
        default:
            guard let cell = tableView.dequeueReusableCell(withIdentifier: AlbumShelfCell.reuseID, for: indexPath) as? AlbumShelfCell else {
                return UITableViewCell()
            }
            let paths = environment.paths
            let apiClient = environment.apiClient
            cell.configure(items: moreByAlbums.map { album in
                AlbumShelfItem(
                    album: album,
                    detail: ArtistDetailViewController.shelfDetail(for: album, in: .albums),
                    artworkURL: album.artwork?.displayURL(paths: paths, apiClient: apiClient, size: 400),
                )
            })
            cell.onSelect = { [weak self] album in
                self?.menus.navigator.open(.album(album.reference))
            }
            cell.onHoldChange = { [weak self] reason, isActive in
                if isActive {
                    self?.model.beginHolding(reason)
                } else {
                    self?.model.endHolding(reason)
                }
            }
            return cell
        }
    }
}
