//
//  ArtistAlbumListViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import MuseAmpDatabaseKit
import SnapKit
import UIKit

/// Show All under an artist's albums: every album of the shelf, downloaded
/// and server ones together, newest first. The library's album list cannot
/// show albums that exist only on the server, so this list takes the merged
/// albums from the artist page and follows its updates.
@MainActor
final class ArtistAlbumListViewController: UIViewController {
    let section: ArtistSection
    private let environment: AppEnvironment
    private let artistKey: String
    private var albums: [ResolvedArtistAlbum]
    private var albumsByID: [String: ResolvedArtistAlbum] = [:]
    private let tableView = UITableView(frame: .zero, style: .plain)
    private var dataSource: UITableViewDiffableDataSource<Int, String>!
    private lazy var menus = MediaMenuDependencies(environment: environment, viewController: self)

    init(
        title: String,
        section: ArtistSection,
        albums: [ResolvedArtistAlbum],
        environment: AppEnvironment,
        artistKey: String,
    ) {
        self.section = section
        self.albums = albums
        self.environment = environment
        self.artistKey = artistKey
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(AmMediaCell.self, forCellReuseIdentifier: AmMediaCell.reuseID)
        tableView.delegate = self
        tableView.estimatedRowHeight = 72
        tableView.applySoftEdgeEffects()
        view.addSubview(tableView)
        tableView.snp.makeConstraints { $0.edges.equalToSuperview() }

        dataSource = UITableViewDiffableDataSource<Int, String>(tableView: tableView) { [weak self] tableView, indexPath, id in
            let cell = tableView.dequeueReusableCell(withIdentifier: AmMediaCell.reuseID, for: indexPath)
            if let self, let cell = cell as? AmMediaCell, let album = albumsByID[id] {
                configure(cell, with: album)
            }
            return cell
        }
        dataSource.defaultRowAnimation = .fade
        applyAlbums(reconfigure: [])
    }

    /// The artist page's newest albums; rows keep their place.
    func update(albums newAlbums: [ResolvedArtistAlbum]) {
        guard newAlbums != albums else { return }
        let previous = albumsByID
        albums = newAlbums
        let changed = newAlbums.filter { previous[$0.id] != nil && previous[$0.id] != $0 }.map(\.id)
        applyAlbums(reconfigure: changed)
    }

    private func applyAlbums(reconfigure: [String]) {
        guard let dataSource else { return }
        var seen: Set<String> = []
        let unique = albums.filter { seen.insert($0.id).inserted }
        albumsByID = Dictionary(unique.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(unique.map(\.id), toSection: 0)
        snapshot.reconfigureItems(reconfigure.filter { snapshot.indexOfItem($0) != nil })
        AnchoredSnapshotApplier.apply(snapshot, to: dataSource, in: tableView)
    }

    private func configure(_ cell: AmMediaCell, with album: ResolvedArtistAlbum) {
        let detail = ArtistDetailViewController.shelfDetail(for: album, in: section)
        let subtitle = album.isServerOnly
            ? [detail, String(localized: "Not downloaded")].joinedForDisplay
            : detail
        cell.configure(
            content: MediaRowContent(
                title: album.displayTitle,
                subtitle: subtitle,
                placeholderIcon: "square.stack.fill",
                cornerRadius: 6,
            ),
            showsDisclosureIndicator: true,
        )
        cell.loadArtwork(url: album.artwork?.displayURL(paths: environment.paths, apiClient: environment.apiClient, size: 160))
    }
}

extension ArtistAlbumListViewController: UITableViewDelegate {
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let id = dataSource.itemIdentifier(for: indexPath), let album = albumsByID[id] else { return }
        menus.navigator.open(.album(album.reference))
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let id = dataSource.itemIdentifier(for: indexPath), let album = albumsByID[id] else { return nil }
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.menu(for: album)
        }
    }

    func tableView(
        _ tableView: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        CellContextMenuPreviewHelper.targetedPreview(for: configuration, in: tableView)
    }

    func tableView(
        _ tableView: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration,
    ) -> UITargetedPreview? {
        CellContextMenuPreviewHelper.targetedPreview(for: configuration, in: tableView)
    }

    private func menu(for album: ResolvedArtistAlbum) -> UIMenu {
        var open: [UIMenuElement] = [
            UIAction(title: String(localized: "Open Album"), image: UIImage(systemName: "chevron.forward")) { [weak self] _ in
                self?.menus.navigator.open(.album(album.reference))
            },
        ]
        if section == .appearsOn, !album.isCompilation {
            open.append(ArtistMenuProvider.goToArtist(
                forAlbumID: album.id,
                artistName: album.artistName,
                excluding: artistKey,
                environment: environment,
                open: { [weak self] artist in self?.menus.navigator.open(.artist(artist)) },
            ))
        }
        return UIMenu(title: album.displayTitle, children: [
            UIMenu(options: .displayInline, children: open),
            UIMenu(options: .displayInline, children: [
                CopyMenuProvider.copyAction(
                    title: String(localized: "Copy Album Name"),
                    subtitle: album.displayTitle,
                    symbol: "square.on.square",
                    value: album.displayTitle,
                ),
            ]),
        ])
    }
}
