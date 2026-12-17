//
//  LibraryUIHelpers.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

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
        TextInputAlertPresenter.present(
            on: viewController,
            title: String(localized: "New Playlist"),
            message: String(localized: "Enter a name for your playlist."),
            placeholder: String(localized: "Playlist Name"),
            text: initialName,
        ) { name in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                AppLog.warning("CreatePlaylistAlertPresenter", "createPlaylist empty name after trim, ignoring")
                return
            }
            // One write for the playlist and its songs (B15).
            let playlist = entries.isEmpty
                ? store.createPlaylist(name: trimmed)
                : store.createPlaylist(name: trimmed, songs: entries)
            onCreated(playlist)
        }
    }
}

// MARK: - Sort options

nonisolated protocol LibrarySortOptionDisplayable: CaseIterable, Equatable, RawRepresentable where RawValue == String {
    var title: String { get }
    var imageName: String { get }
}

nonisolated extension LibrarySortOptionDisplayable {
    /// The option as Sort By shows it; the raw value is the ID it sends
    /// back.
    var menuSortOption: MenuSortOption {
        MenuSortOption(id: rawValue, title: title, symbol: imageName)
    }
}

// MARK: - Shared Library Utilities

enum LibraryUI {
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

// MARK: - Detail Pages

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

    /// `locate` turns a menu's row key into the row's index path now.
    func contextMenuTargetedPreview(
        for configuration: UIContextMenuConfiguration,
        locate: ((MenuItemID) -> IndexPath?)? = nil,
    ) -> UITargetedPreview? {
        MenuPreview.targetedPreview(for: configuration, in: tableView, locate: locate)
    }
}
