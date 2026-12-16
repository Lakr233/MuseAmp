//
//  SidebarViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Combine
import MuseAmpDatabaseKit
import SnapKit
import Then
import UIKit

// MARK: - Sidebar Data Model

nonisolated enum SidebarSection: Int, Hashable {
    case navigation
    case library
    case playlists
    case settings

    var showsHeader: Bool {
        self == .library || self == .playlists
    }
}

nonisolated enum SidebarItem: Hashable {
    case destination(RootDestination)
    case playlist(UUID)
}

// MARK: - SidebarPlaylistCell

private final class SidebarPlaylistCell: UICollectionViewListCell {
    static let coverSideLength: CGFloat = 28

    private static let coverSize = CGSize(width: coverSideLength, height: coverSideLength)
    private static let spacerImage: UIImage = UIGraphicsImageRenderer(size: coverSize).image { _ in }
    private static let defaultPlaceholder: UIImage = .avatar

    let coverImageView = UIImageView()
    private(set) var representedPlaylistID: UUID?
    private var isCoverImageViewConfigured = false
    private weak var internalImageView: UIImageView?

    func applyPlaylist(name: String, coverImage: UIImage?, playlistID: UUID) {
        representedPlaylistID = playlistID
        var content = UIListContentConfiguration.sidebarCell()
        content.text = name
        content.image = Self.spacerImage
        content.imageProperties.cornerRadius = 4
        content.imageProperties.maximumSize = Self.coverSize
        contentConfiguration = content

        configureCoverImageViewIfNeeded()
        internalImageView = nil
        coverImageView.image = coverImage ?? Self.defaultPlaceholder
    }

    func updateCover(_ image: UIImage) {
        coverImageView.image = image
        setNeedsLayout()
        layoutIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard isCoverImageViewConfigured else { return }

        contentView.bringSubviewToFront(coverImageView)

        let ref: UIImageView
        if let cached = internalImageView {
            ref = cached
        } else if let found = findInternalImageView(in: contentView) {
            internalImageView = found
            ref = found
        } else {
            return
        }

        let frame = ref.convert(ref.bounds, to: contentView)
        guard frame.width > 0 else { return }
        coverImageView.frame = frame
    }

    private func configureCoverImageViewIfNeeded() {
        guard !isCoverImageViewConfigured else { return }
        isCoverImageViewConfigured = true
        coverImageView.contentMode = .scaleAspectFill
        coverImageView.clipsToBounds = true
        coverImageView.layer.cornerRadius = 4
        coverImageView.isUserInteractionEnabled = false
        contentView.addSubview(coverImageView)
    }

    private func findInternalImageView(in view: UIView) -> UIImageView? {
        for subview in view.subviews where subview !== coverImageView {
            if let imageView = subview as? UIImageView {
                return imageView
            }
            if let found = findInternalImageView(in: subview) {
                return found
            }
        }
        return nil
    }
}

// MARK: - SidebarViewController

final class SidebarViewController: UIViewController {
    private static let maxSidebarPlaylists = 8

    let environment: AppEnvironment

    /// A tap on a row, the selected row included. The owner decides what
    /// to show and reports it back through `selectItem(_:)`.
    var onItemTapped: (SidebarItem) -> Void = { _ in }
    /// Asks the owner to show another destination because the selected one
    /// is gone, such as Search after the server is removed.
    var onFallbackDestination: (RootDestination) -> Void = { _ in }
    var onPlaylistsDidReload: ([UUID]) -> Void = { _ in }
    var onImportPlaylistRequested: () -> Void = {}

    /// What the owner shows, as last reported through `selectItem(_:)`.
    private(set) var selectedDestination: RootDestination = .albums
    private(set) var selectedPlaylistID: UUID?

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<SidebarSection, SidebarItem>!
    private nonisolated(unsafe) var notificationObservers: [any NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private lazy var playlistMenuProvider = PlaylistContextMenuProvider(
        playlistStore: environment.playlistStore,
        viewController: self,
    )

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        setupCollectionView()
        configureDataSource()
        dataSource.apply(buildSnapshot(), animatingDifferences: false)
        observeNotifications()
        observeDownloadTasks()

        highlightSelection()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        #if targetEnvironment(macCatalyst)
            // The sidebar has no title or bar items. On Mac its empty bar
            // would only push the first row down below the traffic lights.
            navigationController?.setNavigationBarHidden(true, animated: false)
        #endif
    }

    deinit {
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Collection View Setup

    private func setupCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, layoutEnvironment in
            var configuration = UICollectionLayoutListConfiguration(appearance: .sidebar)
            configuration.showsSeparators = false
            configuration.backgroundColor = .clear
            let sections = self?.dataSource?.snapshot().sectionIdentifiers ?? []
            configuration.headerMode = Self.headerMode(forSectionAt: sectionIndex, in: sections)
            return NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: layoutEnvironment)
        }

        collectionView = UICollectionView(frame: UIScreen.main.bounds, collectionViewLayout: layout).then {
            $0.backgroundColor = .clear
            $0.delegate = self
            $0.applySoftEdgeEffects()
        }

        view.addSubview(collectionView)
        collectionView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }

    /// Sections are looked up by position in the current snapshot: the
    /// Search section is left out when no server is configured, so a
    /// section's position is not its raw value.
    nonisolated static func headerMode(
        forSectionAt sectionIndex: Int,
        in sections: [SidebarSection],
    ) -> UICollectionLayoutListConfiguration.HeaderMode {
        guard sections.indices.contains(sectionIndex), sections[sectionIndex].showsHeader else {
            return .none
        }
        return .supplementary
    }

    // MARK: - Data Source Configuration

    private func configureDataSource() {
        let destinationRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, RootDestination> {
            cell, _, destination in
            var content = UIListContentConfiguration.sidebarCell()
            content.text = destination.title
            content.image = UIImage(systemName: destination.imageName)
            cell.contentConfiguration = content
        }

        let playlistRegistration = UICollectionView.CellRegistration<SidebarPlaylistCell, UUID> {
            [weak self] cell, _, playlistID in
            guard let self else { return }
            let playlistModel = environment.playlistStore.playlist(for: playlistID)
            let name = playlistModel?.name ?? String(localized: "Playlist")
            let coverImage = playlistModel?.coverImageData.flatMap(UIImage.init(data:))

            cell.applyPlaylist(name: name, coverImage: coverImage, playlistID: playlistID)

            if coverImage == nil, let playlistModel, !playlistModel.songs.isEmpty {
                let apiBaseURL = environment.apiClient.baseURL
                let paths = environment.paths
                Task { @MainActor [weak self, weak cell] in
                    guard let self, let cell else { return }
                    let image = await environment.playlistCoverArtworkCache.cachedOrRenderedImage(
                        for: playlistModel,
                        sideLength: SidebarPlaylistCell.coverSideLength,
                        scale: UIScreen.main.scale,
                        paths: paths,
                        apiBaseURL: apiBaseURL,
                    )
                    guard cell.representedPlaylistID == playlistID else { return }
                    cell.updateCover(image)
                }
            }
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader,
        ) { [weak self] headerView, _, indexPath in
            guard let self else { return }
            var content = UIListContentConfiguration.sidebarHeader()
            let section = dataSource.snapshot().sectionIdentifiers[indexPath.section]
            switch section {
            case .library:
                content.text = String(localized: "Library")
            case .playlists:
                content.text = String(localized: "Playlists")
            default:
                break
            }
            headerView.contentConfiguration = content
        }

        dataSource = UICollectionViewDiffableDataSource<SidebarSection, SidebarItem>(collectionView: collectionView) {
            (collectionView: UICollectionView, indexPath: IndexPath, item: SidebarItem) -> UICollectionViewCell? in
            switch item {
            case let .destination(destination):
                collectionView.dequeueConfiguredReusableCell(
                    using: destinationRegistration, for: indexPath, item: destination,
                )
            case let .playlist(id):
                collectionView.dequeueConfiguredReusableCell(
                    using: playlistRegistration, for: indexPath, item: id,
                )
            }
        }

        dataSource.supplementaryViewProvider = {
            (collectionView: UICollectionView, kind: String, indexPath: IndexPath) -> UICollectionReusableView? in
            guard kind == UICollectionView.elementKindSectionHeader else { return nil }
            return collectionView.dequeueConfiguredReusableSupplementary(
                using: headerRegistration, for: indexPath,
            )
        }
    }

    // MARK: - Snapshots

    private func buildSnapshot() -> NSDiffableDataSourceSnapshot<SidebarSection, SidebarItem> {
        var snapshot = NSDiffableDataSourceSnapshot<SidebarSection, SidebarItem>()

        if isSearchAvailable {
            snapshot.appendSections([.navigation])
            snapshot.appendItems([.destination(.search)], toSection: .navigation)
        }

        snapshot.appendSections([.library])
        var libraryItems: [SidebarItem] = [
            .destination(.albums),
            .destination(.songs),
        ]
        if isDownloadsListed {
            libraryItems.append(.destination(.downloads))
        }
        libraryItems.append(.destination(.playlistList))
        snapshot.appendItems(libraryItems, toSection: .library)

        snapshot.appendSections([.playlists])
        snapshot.appendItems(orderedSidebarPlaylists().map { .playlist($0.id) }, toSection: .playlists)

        snapshot.appendSections([.settings])
        snapshot.appendItems([.destination(.settings)], toSection: .settings)

        return snapshot
    }

    func reloadPlaylistsSection() {
        environment.playlistStore.reload()

        var snapshot = buildSnapshot()
        let playlistItems = snapshot.itemIdentifiers(inSection: .playlists)
        if !playlistItems.isEmpty {
            snapshot.reconfigureItems(playlistItems)
        }
        dataSource.apply(snapshot, animatingDifferences: true)
        highlightSelection()

        onPlaylistsDidReload(environment.playlistStore.playlists.map(\.id))
    }

    // MARK: - Observers

    private func observeNotifications() {
        observe(.playlistsDidChange) { [weak self] _ in
            self?.reloadPlaylistsSection()
        }
        observe(.playlistArtworkDidUpdate) { [weak self] notification in
            guard let playlistIDs = notification.userInfo?[AppNotificationUserInfoKey.playlistIDs] as? [UUID],
                  !playlistIDs.isEmpty
            else { return }
            self?.reconfigurePlaylistItems(Set(playlistIDs))
        }
        observe(.serverConfigurationDidChange) { [weak self] _ in
            self?.handleDestinationAvailabilityDidChange()
        }
    }

    private func observe(_ name: Notification.Name, handler: @escaping @MainActor (Notification) -> Void) {
        let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { rawNotification in
            nonisolated(unsafe) let notification = rawNotification
            MainActor.assumeIsolated {
                handler(notification)
            }
        }
        notificationObservers.append(observer)
    }

    /// Downloads shows only while the download queue has tasks, so the item
    /// comes and goes as the queue fills and empties.
    private func observeDownloadTasks() {
        environment.downloadManager.tasksPublisher
            .map { !$0.isEmpty }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleDestinationAvailabilityDidChange()
            }
            .store(in: &cancellables)
    }

    private func handleDestinationAvailabilityDidChange() {
        let fallbackDestination = Self.fallbackDestination(
            for: selectedDestination,
            isPlaylistSelected: selectedPlaylistID != nil,
            isSearchAvailable: isSearchAvailable,
        )
        dataSource.apply(buildSnapshot(), animatingDifferences: true) { [weak self] in
            guard let self else { return }
            if let fallbackDestination {
                onFallbackDestination(fallbackDestination)
            }
            highlightSelection()
        }
    }

    private func reconfigurePlaylistItems(_ playlistIDs: Set<UUID>) {
        var snapshot = dataSource.snapshot()
        let itemsToReconfigure = snapshot.itemIdentifiers.filter { item in
            guard case let .playlist(playlistID) = item else { return false }
            return playlistIDs.contains(playlistID)
        }
        guard !itemsToReconfigure.isEmpty else { return }

        snapshot.reconfigureItems(itemsToReconfigure)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    private func orderedSidebarPlaylists() -> [Playlist] {
        Self.sidebarPlaylists(
            environment.playlistStore.playlists,
            keeping: selectedPlaylistID,
            limit: Self.maxSidebarPlaylists,
        )
    }

    /// Liked Songs, then the most recently changed playlists, up to `limit`.
    /// The open playlist is added at the end when it falls outside them, so
    /// the row of the page on screen stays in the sidebar.
    nonisolated static func sidebarPlaylists(
        _ playlists: [Playlist],
        keeping selectedPlaylistID: UUID?,
        limit: Int,
    ) -> [Playlist] {
        let likedSongs = playlists.first(where: { $0.isLikedSongsPlaylist })
        let others = playlists
            .filter { $0.id != likedSongs?.id }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(max(0, likedSongs == nil ? limit : limit - 1))
        var listed = (likedSongs.map { [$0] } ?? []) + others
        if let selectedPlaylistID,
           !listed.contains(where: { $0.id == selectedPlaylistID }),
           let selected = playlists.first(where: { $0.id == selectedPlaylistID })
        {
            listed.append(selected)
        }
        return listed
    }

    private var isSearchAvailable: Bool {
        AppPreferences.currentSubsonicConfiguration != nil
    }

    private var isDownloadsListed: Bool {
        Self.isDownloadsListed(
            hasDownloadTasks: !environment.downloadManager.tasksPublisher.value.isEmpty,
            selection: currentSelection,
        )
    }

    /// Downloads is listed while the queue has tasks, and stays while its
    /// page is open after the queue empties, so the page and the rows below
    /// it do not move under the user. It leaves once something else is
    /// selected.
    nonisolated static func isDownloadsListed(hasDownloadTasks: Bool, selection: SidebarItem) -> Bool {
        hasDownloadTasks || selection == .destination(.downloads)
    }

    /// The page to show when the selected sidebar item goes away: Search
    /// falls back to Albums. Downloads never goes away while it is open.
    nonisolated static func fallbackDestination(
        for selectedDestination: RootDestination,
        isPlaylistSelected: Bool,
        isSearchAvailable: Bool,
    ) -> RootDestination? {
        guard !isPlaylistSelected else { return nil }
        switch selectedDestination {
        case .search where !isSearchAvailable:
            return .albums
        default:
            return nil
        }
    }

    // MARK: - Selection

    /// The rows shown, top to bottom.
    var listedItems: [SidebarItem] {
        isViewLoaded ? dataSource.snapshot().itemIdentifiers : []
    }

    var currentSelection: SidebarItem {
        selectedPlaylistID.map(SidebarItem.playlist) ?? .destination(selectedDestination)
    }

    /// Highlights what the owner shows. Rows that come and go with the
    /// selection, Downloads and the open playlist, are updated first.
    func selectItem(_ item: SidebarItem) {
        switch item {
        case let .destination(destination):
            selectedDestination = destination
            selectedPlaylistID = nil
        case let .playlist(id):
            selectedPlaylistID = id
        }
        guard isViewLoaded else { return }

        let snapshot = buildSnapshot()
        guard snapshot.itemIdentifiers != dataSource.snapshot().itemIdentifiers else {
            highlightSelection()
            return
        }
        dataSource.apply(snapshot, animatingDifferences: true) { [weak self] in
            self?.highlightSelection()
        }
        // Highlight now as well, so a row that already exists does not
        // wait for the animation.
        highlightSelection()
    }

    private func highlightSelection() {
        guard let indexPath = dataSource.indexPath(for: currentSelection) else {
            for selected in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: selected, animated: false)
            }
            return
        }
        guard collectionView.indexPathsForSelectedItems != [indexPath] else { return }
        collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
    }

    private func contextMenu(for playlistID: UUID) -> UIMenu? {
        playlistMenuProvider.menu(
            playlistProvider: { [weak self] in
                self?.environment.playlistStore.playlist(for: playlistID)
            },
            onOpen: { [weak self] playlist in
                self?.onItemTapped(.playlist(playlist.id))
            },
            onImport: { [weak self] in
                self?.onImportPlaylistRequested()
            },
            onDidChange: { [weak self] in
                self?.reloadPlaylistsSection()
            },
        )
    }
}

// MARK: - UICollectionViewDelegate

extension SidebarViewController: UICollectionViewDelegate {
    /// A tap on the selected row changes no selection, so UIKit may not
    /// report it as one; it is passed on here instead.
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard collectionView.indexPathsForSelectedItems?.contains(indexPath) == true else { return true }
        if let item = dataSource.itemIdentifier(for: indexPath) {
            onItemTapped(item)
        }
        return false
    }

    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        // The owner reports what it shows back through selectItem(_:). A
        // Settings sheet leaves the previous row selected.
        onItemTapped(item)
    }

    func collectionView(
        _: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point _: CGPoint,
    ) -> UIContextMenuConfiguration? {
        guard let item = dataSource.itemIdentifier(for: indexPath),
              case let .playlist(playlistID) = item,
              environment.playlistStore.playlist(for: playlistID) != nil
        else {
            return nil
        }

        return UIContextMenuConfiguration(
            identifier: playlistID.uuidString as NSString,
            previewProvider: nil,
        ) { [weak self] _ in
            self?.contextMenu(for: playlistID)
        }
    }
}
