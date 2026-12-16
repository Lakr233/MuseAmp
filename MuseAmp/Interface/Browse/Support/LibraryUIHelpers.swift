//
//  LibraryUIHelpers.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AlertController
import Combine
import ConfigurableKit
import MuseAmpDatabaseKit
import MuseAmpPlayerKit
import SnapKit
import UIKit

// MARK: - Presenters

enum ActivitySheetPresenter {
    static func present(
        on viewController: UIViewController,
        items: [Any],
        barButtonItem: UIBarButtonItem? = nil,
        sourceView: UIView? = nil,
        sourceRect: CGRect? = nil,
        completion: UIActivityViewController.CompletionWithItemsHandler? = nil,
    ) {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = completion
        if let popover = controller.popoverPresentationController {
            if let barButtonItem {
                popover.barButtonItem = barButtonItem
            } else if let resolvedSourceView = sourceView ?? viewController.view {
                popover.sourceView = resolvedSourceView
                popover.sourceRect = sourceRect ?? resolvedSourceView.bounds
            }
        }
        viewController.presentOnTop(controller, animated: true)
    }
}

enum CreatePlaylistAlertPresenter {
    static func present(
        on viewController: UIViewController,
        store: PlaylistStore,
        initialName: String = "",
        entries: [PlaylistEntry] = [],
        onCreated: @escaping @MainActor (Playlist) -> Void = { _ in },
    ) {
        let alert = AlertInputViewController(
            title: "New Playlist",
            message: "Enter a name for your playlist.",
            placeholder: "Playlist Name",
            text: initialName,
        ) { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                AppLog.warning("CreatePlaylistAlertPresenter", "createPlaylist empty name after trim, ignoring")
                return
            }
            let playlist = store.createPlaylist(name: trimmed)
            for entry in entries {
                _ = store.addSong(entry, to: playlist.id)
            }
            onCreated(playlist)
        }
        viewController.presentOnTop(alert, animated: true)
    }
}

// MARK: - Menu Dependencies & Builders

@MainActor
final class MediaMenuDependencies {
    private let environment: AppEnvironment
    private weak var viewController: UIViewController?
    private let includesExport: Bool

    lazy var playback = PlaybackMenuProvider(playbackController: environment.playbackController)
    lazy var playlist = AddToPlaylistMenuProvider(
        playlistStore: environment.playlistStore,
        viewController: viewController,
    )
    lazy var export = SongExportPresenter(
        viewController: viewController,
        lyricsStore: environment.lyricsCacheStore,
        locations: environment.paths,
        apiClient: environment.apiClient,
        libraryDatabase: environment.libraryDatabase,
    )

    lazy var songContext = SongContextMenuProvider(
        playlistMenuProvider: playlist,
        exportPresenter: includesExport ? export : nil,
        lyricsReloadService: environment.lyricsReloadService,
        viewController: viewController,
    )
    lazy var albumNavigation = AlbumNavigationHelper(
        environment: environment,
        viewController: viewController,
    )

    init(environment: AppEnvironment, viewController: UIViewController, includesExport: Bool = true) {
        self.environment = environment
        self.viewController = viewController
        self.includesExport = includesExport
    }
}

nonisolated protocol LibrarySortOptionDisplayable: CaseIterable, Equatable {
    var title: String { get }
    var imageName: String { get }
}

enum SelectionEditingMenuBuilder {
    static func build(
        hasSelection: Bool,
        emptyMenu: () -> UIMenu,
        availablePlaylists: [Playlist],
        playlistMenuProvider: AddToPlaylistMenuProvider,
        selectedEntries: @escaping () -> [PlaylistEntry],
        onCreatePlaylist: @escaping () -> Void,
        onExport: (() -> Void)? = nil,
        copyActions: [UIAction] = [],
        onDelete: @escaping () -> Void,
    ) -> UIMenu {
        guard hasSelection else { return emptyMenu() }

        var elements: [UIMenuElement] = []
        if !availablePlaylists.isEmpty {
            elements.append(playlistMenuProvider.menu(
                songsProvider: selectedEntries,
                playlistsProvider: { availablePlaylists },
                title: String(localized: "Add to Playlist"),
                allowsCreatingPlaylist: false,
            ))
        }
        elements.append(UIAction(
            title: String(localized: "New Playlist"),
            image: UIImage(systemName: "plus.rectangle.on.folder"),
        ) { _ in onCreatePlaylist() })

        if let onExport {
            elements.append(UIAction(
                title: String(localized: "Export Selected"),
                image: UIImage(systemName: "square.and.arrow.up"),
            ) { _ in onExport() })
        }
        if !copyActions.isEmpty {
            elements.append(CopyMenuProvider.menu(children: copyActions))
        }
        elements.append(UIAction(
            title: String(localized: "Delete Selected"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive,
        ) { _ in onDelete() })

        return UIMenu(children: elements)
    }
}

// MARK: - Shared Library Utilities

enum LibraryUI {
    static func makeSortMenu<Option: LibrarySortOptionDisplayable>(
        selected: Option,
        inline: Bool = false,
        onSelect: @escaping (Option) -> Void,
    ) -> UIMenu {
        let actions = Option.allCases.map { option in
            UIAction(
                title: option.title,
                image: UIImage(systemName: option.imageName),
                state: option == selected ? .on : .off,
            ) { _ in onSelect(option) }
        }
        if inline {
            return UIMenu(
                title: String(localized: "Sort By"),
                image: UIImage(systemName: "arrow.up.arrow.down"),
                options: .displayInline,
                children: actions,
            )
        }
        let sortMenu = UIMenu(
            title: String(localized: "Sort By"),
            image: UIImage(systemName: "arrow.up.arrow.down"),
            children: actions,
        )
        return UIMenu(options: .displayInline, children: [sortMenu])
    }

    static func observeCleanSongTitle(
        in cancellables: inout Set<AnyCancellable>,
        onChange: @escaping @MainActor () -> Void,
    ) {
        ConfigurableKit.publisher(forKey: AppPreferences.cleanSongTitleKey, type: Bool.self)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { _ in onChange() }
            .store(in: &cancellables)
    }

    static func reconfigureAllItems(
        in dataSource: UITableViewDiffableDataSource<some Hashable & Sendable, some Hashable & Sendable>?,
    ) {
        guard let dataSource else { return }
        var snapshot = dataSource.snapshot()
        let items = snapshot.itemIdentifiers
        guard !items.isEmpty else { return }
        snapshot.reconfigureItems(items)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    static func localTracks(
        inAlbumID albumID: String,
        databaseManager: DatabaseManager,
        caller: Any,
        context: String,
    ) -> [AudioTrackRecord] {
        do {
            return try databaseManager.tracks(inAlbumID: albumID)
        } catch {
            AppLog.error(caller, "\(context) tracks query failed albumID=\(albumID) error=\(error)")
            return []
        }
    }

    static func repairArtworkAction(
        for track: AudioTrackRecord,
        on viewController: UIViewController,
        repairService: TrackArtworkRepairService,
    ) -> UIAction? {
        guard track.trackID.isCatalogID || track.albumID.isCatalogID else { return nil }
        return TrackArtworkRepairPresenter.makeMenuAction { [weak viewController] _ in
            guard let viewController else { return }
            TrackArtworkRepairPresenter.present(
                on: viewController,
                track: track,
                repairService: repairService,
            )
        }
    }

    static func repairArtworkAction(
        forTrackID trackID: String,
        on viewController: UIViewController,
        environment: AppEnvironment,
    ) -> UIAction? {
        guard let localTrack = environment.libraryDatabase.trackOrNil(byID: trackID) else { return nil }
        return repairArtworkAction(
            for: localTrack,
            on: viewController,
            repairService: environment.trackArtworkRepairService,
        )
    }

    static func handleTrackTap(
        _ playbackTrack: PlaybackTrack,
        in queue: () -> [PlaybackTrack],
        source: PlaybackSource,
        playbackController: PlaybackController,
    ) async {
        let snapshot = playbackController.latestSnapshot
        if snapshot.state == .playing || snapshot.state == .buffering {
            if playbackTrack.id == snapshot.currentTrack?.id {
                playbackController.seek(to: 0)
                return
            }
            let result = await playbackController.playNext([playbackTrack])
            switch result {
            case .alreadyQueued:
                playbackController.next()
            case .queued, .failed:
                PlaybackFeedbackPresenter.presentPlayNextResult(result, tracks: [playbackTrack])
            default:
                break
            }
        } else if await !playbackController.play(track: playbackTrack, in: queue(), source: source) {
            PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play"))
        }
    }
}

// MARK: - Cell Tint Highlight

@MainActor
final class CellTintHighlightView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.tintColor.withAlphaComponent(0.1)
        alpha = 0
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func install(in contentView: UIView) {
        contentView.insertSubview(self, at: 0)
        snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }

    func setHighlighted(_ highlighted: Bool) {
        if highlighted {
            Interface.animate(duration: 0) {
                self.alpha = 1
            }
        } else {
            Interface.animate(duration: 0.25) {
                self.alpha = 0
            }
        }
    }

    func reset() {
        Interface.animate(duration: 0) {
            self.alpha = 0
        }
    }
}

// MARK: - Search Highlighting & Artwork Helpers

extension AmSongCell {
    func applySearchHighlight(
        title: String? = nil,
        subtitle: String? = nil,
        query: String,
        subtitleColor: UIColor = .secondaryLabel,
    ) {
        if let title {
            setAttributedTitle(SearchHighlightHelper.attributedString(
                text: title,
                query: query,
                font: .systemFont(ofSize: 16),
                color: .label,
            ))
        }
        setAttributedSubtitle(subtitle.flatMap(\.nilIfEmpty).map {
            SearchHighlightHelper.attributedString(
                text: $0,
                query: query,
                font: .systemFont(ofSize: 13),
                color: subtitleColor,
            )
        })
    }
}

extension AmMediaCell {
    func applySearchHighlight(
        title: String? = nil,
        subtitle: String? = nil,
        query: String,
        subtitleFontSize: CGFloat = 13,
        subtitleColor: UIColor = .secondaryLabel,
    ) {
        if let title {
            setAttributedTitle(SearchHighlightHelper.attributedString(
                text: title,
                query: query,
                font: .systemFont(ofSize: 16),
                color: .label,
            ))
        }
        if let subtitle {
            setAttributedSubtitle(SearchHighlightHelper.attributedString(
                text: subtitle,
                query: query,
                font: .systemFont(ofSize: subtitleFontSize),
                color: subtitleColor,
            ))
        }
    }
}

extension MediaDetailViewController {
    func observeDetailPlaybackTrackChange(
        playbackController: PlaybackController,
        in cancellables: inout Set<AnyCancellable>,
        onChange: @escaping @MainActor () -> Void,
    ) {
        playbackController.$snapshot
            .map(\.currentTrack?.id)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { _ in onChange() }
            .store(in: &cancellables)
    }

    func contextMenuTargetedPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        CellContextMenuPreviewHelper.targetedPreview(for: configuration, in: tableView)
    }
}
