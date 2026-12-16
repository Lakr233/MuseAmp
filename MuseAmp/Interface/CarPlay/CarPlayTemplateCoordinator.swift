//
//  CarPlayTemplateCoordinator.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

#if canImport(CarPlay) && !targetEnvironment(macCatalyst)
    import CarPlay
    import Combine
    import UIKit

    /// Builds and updates the CarPlay templates: one root list whose tab
    /// strip switches it between Now Playing, Albums, Songs and Playlists,
    /// the drill-in lists, and the shared Now Playing template. Content
    /// comes from `CarPlayLibraryProvider`; this type only turns it into
    /// templates.
    @MainActor
    final class CarPlayTemplateCoordinator: NSObject {
        /// The stack depth CarPlay allows audio apps, root included.
        static let maximumTemplateDepth = 5

        enum ListSource: Hashable {
            case tab(CarPlayRootTab)
            case albumDetail(albumID: String)
            case playlistDetail(id: UUID)
            case upNext

            /// Lists of the queue, which change whenever playback moves.
            var followsPlayback: Bool {
                switch self {
                case .tab(.nowPlaying), .upNext:
                    true
                case .tab, .albumDetail, .playlistDetail:
                    false
                }
            }
        }

        /// A place in a template that shows artwork, filled in once the
        /// artwork is loaded at the size that place needs.
        struct ArtworkTarget {
            let artwork: CarPlayArtwork
            let size: CGSize
            let apply: (UIImage) -> Void
        }

        /// A list template kept in step with its content.
        final class ManagedList {
            /// What the list shows. The root list changes it with its tab.
            var source: ListSource
            /// The root list, which carries the tab strip.
            let isRoot: Bool
            weak var template: CPListTemplate?
            var appliedContent: CarPlayListContent?
            /// Plain rows, kept for their playing indicators.
            var items: [(item: CPListItem, row: CarPlayRow)] = []
            var artworkTargets: [ArtworkTarget] = []
            var artworkTask: Task<Void, Never>?

            init(source: ListSource, template: CPListTemplate, isRoot: Bool = false) {
                self.source = source
                self.template = template
                self.isRoot = isRoot
            }
        }

        enum RefreshScope: Hashable {
            case library
            case artwork
            case playback
        }

        let environment: AppEnvironment
        let interfaceController: CPInterfaceController
        let provider: CarPlayLibraryProvider
        let artworkLoader: CarPlayArtworkLoader
        var managedLists: [ManagedList] = []
        var tabSelection = CarPlayTabSelection()
        var cancellables: Set<AnyCancellable> = []
        var notificationTokens: [NSObjectProtocol] = []
        var pendingRefreshScopes: Set<RefreshScope> = []
        var refreshTask: Task<Void, Never>?

        init(environment: AppEnvironment, interfaceController: CPInterfaceController) {
            self.environment = environment
            self.interfaceController = interfaceController
            provider = CarPlayLibraryProvider(environment: environment)
            artworkLoader = CarPlayArtworkLoader(environment: environment)
            super.init()
        }

        var limits: CarPlayListLimits {
            CarPlayListLimits(
                maximumItemCount: Int(CPListTemplate.maximumItemCount),
                maximumSectionCount: Int(CPListTemplate.maximumSectionCount),
            )
        }

        var playingTrackID: String? {
            environment.playbackController.latestSnapshot.currentTrack?.id
        }

        // MARK: - Lifecycle

        func start() {
            AppLog.info(
                self,
                "start maximumItemCount=\(CPListTemplate.maximumItemCount) maximumSectionCount=\(CPListTemplate.maximumSectionCount)",
            )
            environment.playbackController.setUIPublishingSuspended(false, for: .carPlay)
            environment.playlistStore.reload()
            artworkLoader.carTraitCollection = interfaceController.carTraitCollection

            let root = makeRootTemplate()
            interfaceController.setRootTemplate(root, animated: false, completion: Self.logIfFailed("setRootTemplate"))

            configureNowPlaying()
            observeChanges()
        }

        func stop() {
            refreshTask?.cancel()
            refreshTask = nil
            for list in managedLists {
                list.artworkTask?.cancel()
            }
            managedLists.removeAll()
            for token in notificationTokens {
                NotificationCenter.default.removeObserver(token)
            }
            notificationTokens.removeAll()
            cancellables.removeAll()
            CPNowPlayingTemplate.shared.remove(self)
            environment.playbackController.persistPlaybackState()
            environment.playbackController.setUIPublishingSuspended(true, for: .carPlay)
        }

        func persistPlaybackState() {
            environment.playbackController.persistPlaybackState()
        }

        // MARK: - Lists

        /// The root list. It shows the selected tab's content below the tab
        /// strip and changes in place when another tab is chosen, so the
        /// navigation stack stays as it is. Its title cannot change after it
        /// is made, so it has none: the tab strip names the page.
        func makeRootTemplate() -> CPListTemplate {
            let template = CPListTemplate(title: nil, sections: [])
            let list = ManagedList(source: .tab(tabSelection.selectedTab), template: template, isRoot: true)
            managedLists.append(list)
            apply(content(for: list), to: list)
            return template
        }

        var rootList: ManagedList? {
            managedLists.first { $0.isRoot && $0.template != nil }
        }

        func makeListTemplate(for source: ListSource) -> CPListTemplate {
            let content = content(for: source, limits: limits)
            let template = CPListTemplate(title: content.title, sections: [])
            let list = ManagedList(source: source, template: template)
            managedLists.append(list)
            apply(content, to: list)
            return template
        }

        func content(for list: ManagedList) -> CarPlayListContent {
            content(for: list.source, limits: list.isRoot ? rootContentLimits : limits)
        }

        func content(for source: ListSource, limits: CarPlayListLimits) -> CarPlayListContent {
            switch source {
            case .tab(.nowPlaying):
                provider.nowPlaying(limits: limits)
            case .tab(.albums):
                provider.albums(limits: limits)
            case .tab(.songs):
                provider.songs(limits: limits)
            case .tab(.playlists):
                provider.playlists(limits: limits)
            case let .albumDetail(albumID):
                provider.albumDetail(albumID: albumID, limits: limits)
            case let .playlistDetail(id):
                provider.playlistDetail(id: id, limits: limits)
            case .upNext:
                provider.upNext(limits: limits)
            }
        }

        func apply(_ content: CarPlayListContent, to list: ManagedList) {
            guard let template = list.template else { return }
            list.artworkTask?.cancel()

            let playingTrackID = playingTrackID
            var items: [(item: CPListItem, row: CarPlayRow)] = []
            var targets: [ArtworkTarget] = []
            let showsHeader = applyHeader(content.header, to: template, targets: &targets)
            var sections: [CPListSection] = list.isRoot ? tabStripSections(for: content, in: template) : []
            for section in content.sections {
                if section.style.isShownInHeader, showsHeader {
                    continue
                }
                let header = section.header
                if let artworkItems = makeArtworkItems(for: section, targets: &targets) {
                    sections.append(makeSection(items: artworkItems, header: header))
                    continue
                }
                let sectionItems = section.rows.map { row in
                    let item = makeItem(for: row, playingTrackID: playingTrackID)
                    items.append((item, row))
                    if row.artwork.needsLoading {
                        targets.append(ArtworkTarget(artwork: row.artwork, size: CPListItem.maximumImageSize) { [weak item] image in
                            item?.setImage(image)
                        })
                    }
                    return item
                }
                sections.append(makeSection(items: sectionItems, header: header))
            }
            template.updateSections(sections)
            template.emptyViewTitleVariants = content.emptyTitle.map { [$0] } ?? []
            template.emptyViewSubtitleVariants = content.emptySubtitle.map { [$0] } ?? []
            list.appliedContent = content
            list.items = items
            list.artworkTargets = targets
            loadArtwork(for: list)
        }

        /// From iOS 26 the car lays a plain section header out left of the
        /// rows and artwork and against the top of the list, but lines a
        /// header that has a button up with them and leaves space above it.
        /// Headers there get a disabled button with an empty image, which
        /// the car does not draw. A header image or subtitle would not do:
        /// the car keeps a gap after an image, even an empty one, and a
        /// subtitle line pushes the title up to the top edge.
        func makeSection(items: [CPListTemplateItem], header: String?) -> CPListSection {
            guard #available(iOS 26.0, *), let header else {
                return CPListSection(items: items, header: header, sectionIndexTitle: nil)
            }
            let layoutButton = CPButton(image: UIImage(), handler: nil)
            layoutButton.isEnabled = false
            return CPListSection(
                items: items,
                header: header,
                headerSubtitle: nil,
                headerImage: nil,
                headerButton: layoutButton,
                sectionIndexTitle: nil,
            )
        }

        func makeItem(for row: CarPlayRow, playingTrackID: String?) -> CPListItem {
            let image = artworkLoader.cachedImage(for: row.artwork, pixelSize: pixelSize(for: CPListItem.maximumImageSize))
                ?? artworkLoader.placeholder(for: row.artwork)
            let item = CPListItem(
                text: row.title,
                detailText: row.detail,
                image: image,
                accessoryImage: nil,
                accessoryType: row.opensDetail ? .disclosureIndicator : .none,
            )
            item.playingIndicatorLocation = .trailing
            item.isPlaying = row.trackID != nil && row.trackID == playingTrackID
            item.handler = { [weak self] _, completion in
                guard let self else {
                    completion()
                    return
                }
                handle(row.action, completion: completion)
            }
            return item
        }

        /// Loads the artwork the list is still showing a placeholder for.
        func loadArtwork(for list: ManagedList) {
            let pending = list.artworkTargets.filter { target in
                artworkLoader.cachedImage(for: target.artwork, pixelSize: pixelSize(for: target.size)) == nil
            }
            guard !pending.isEmpty else { return }
            list.artworkTask = Task { @MainActor [weak self] in
                for target in pending {
                    guard let self, !Task.isCancelled else { return }
                    let pixelSize = pixelSize(for: target.size)
                    guard let image = await artworkLoader.image(for: target.artwork, pixelSize: pixelSize),
                          !Task.isCancelled
                    else {
                        continue
                    }
                    target.apply(image)
                }
            }
        }

        /// The artwork shown in a target: the cached image when there is
        /// one, otherwise a placeholder of the same size.
        func initialImage(for artwork: CarPlayArtwork, size: CGSize) -> UIImage {
            artworkLoader.cachedImage(for: artwork, pixelSize: pixelSize(for: size))
                ?? artworkLoader.placeholder(for: artwork, size: size)
                ?? UIImage()
        }

        /// The longer side of `size`, in the car display's pixels.
        func pixelSize(for size: CGSize) -> CGFloat {
            let scale = max(interfaceController.carTraitCollection.displayScale, 1)
            return max(size.width, size.height) * scale
        }

        // MARK: - Navigation

        func handle(_ action: CarPlayRowAction, completion: @escaping () -> Void) {
            switch action {
            case let .openAlbum(albumID):
                pushList(.albumDetail(albumID: albumID))
                completion()
            case let .openPlaylist(id):
                pushList(.playlistDetail(id: id))
                completion()
            case .showNowPlaying:
                showNowPlaying()
                completion()
            case .playAlbum, .playLibrary, .playPlaylist, .skipToQueueTrack:
                Task { @MainActor [weak self] in
                    guard let self else {
                        completion()
                        return
                    }
                    let started = await provider.perform(action)
                    completion()
                    if started {
                        showNowPlaying()
                    }
                }
            }
        }

        func pushList(_ source: ListSource) {
            let template = makeListTemplate(for: source)
            push(template)
        }

        func push(_ template: CPTemplate) {
            if interfaceController.templates.count >= Self.maximumTemplateDepth {
                AppLog.info(self, "push reached maximum depth, returning to root first")
                interfaceController.popToRootTemplate(animated: false, completion: Self.logIfFailed("popToRootTemplate"))
            }
            interfaceController.pushTemplate(template, animated: true, completion: Self.logIfFailed("pushTemplate"))
        }

        /// Shows Now Playing, returning to it when it is already on the stack.
        func showNowPlaying() {
            let nowPlaying = CPNowPlayingTemplate.shared
            if interfaceController.topTemplate === nowPlaying {
                return
            }
            if interfaceController.templates.contains(where: { $0 === nowPlaying }) {
                interfaceController.pop(to: nowPlaying, animated: true, completion: Self.logIfFailed("pop to Now Playing"))
                return
            }
            push(nowPlaying)
        }

        private nonisolated static func logIfFailed(_ operation: String) -> @Sendable (Bool, (any Error)?) -> Void {
            { _, error in
                if let error {
                    AppLog.error(CarPlayTemplateCoordinator.self, "\(operation) failed error=\(error)")
                }
            }
        }

        // MARK: - Updates

        func observeChanges() {
            let center = NotificationCenter.default
            let libraryNotifications: [(Notification.Name, Any?)] = [
                (.libraryDidSync, nil),
                (.playHistoryDidChange, nil),
                (.playlistsDidChange, environment.playlistStore),
            ]
            for (name, object) in libraryNotifications {
                notificationTokens.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.scheduleRefresh(.library)
                    }
                })
            }
            notificationTokens.append(center.addObserver(
                forName: .artworkDidUpdate,
                object: nil,
                queue: .main,
            ) { [weak self] notification in
                let trackIDs = notification.userInfo?[AppNotificationUserInfoKey.trackIDs] as? [String] ?? []
                MainActor.assumeIsolated {
                    self?.artworkLoader.invalidate(trackIDs: trackIDs)
                    self?.scheduleRefresh(.artwork)
                }
            })
            notificationTokens.append(center.addObserver(
                forName: .playlistArtworkDidUpdate,
                object: environment.playlistStore,
                queue: .main,
            ) { [weak self] notification in
                let playlistIDs = notification.userInfo?[AppNotificationUserInfoKey.playlistIDs] as? [UUID] ?? []
                MainActor.assumeIsolated {
                    self?.artworkLoader.invalidate(playlistIDs: playlistIDs)
                    self?.scheduleRefresh(.artwork)
                }
            })

            environment.playbackController.$snapshot
                .receive(on: DispatchQueue.main)
                .removeDuplicates { lhs, rhs in
                    lhs.currentTrack?.id == rhs.currentTrack?.id
                        && lhs.playerIndex == rhs.playerIndex
                        && lhs.queue.map(\.id) == rhs.queue.map(\.id)
                        && lhs.shuffled == rhs.shuffled
                        && lhs.repeatMode == rhs.repeatMode
                }
                .sink { [weak self] _ in
                    self?.scheduleRefresh(.playback)
                }
                .store(in: &cancellables)
        }

        /// Coalesces bursts of changes, such as an import posting one
        /// library change per song, into one template update.
        func scheduleRefresh(_ scope: RefreshScope) {
            pendingRefreshScopes.insert(scope)
            guard refreshTask == nil else { return }
            refreshTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, !Task.isCancelled else { return }
                refreshTask = nil
                let scopes = pendingRefreshScopes
                pendingRefreshScopes.removeAll()
                performRefresh(scopes)
            }
        }

        func performRefresh(_ scopes: Set<RefreshScope>) {
            managedLists.removeAll { $0.template == nil }
            AppLog.verbose(self, "performRefresh scopes=\(scopes) lists=\(managedLists.count)")
            let reloadsContent = scopes.contains(.library) || scopes.contains(.artwork)
            for list in managedLists {
                if reloadsContent || list.source.followsPlayback {
                    let content = content(for: list)
                    if scopes.contains(.artwork) || content != list.appliedContent {
                        apply(content, to: list)
                        continue
                    }
                }
                updatePlayingIndicators(in: list)
            }
            if scopes.contains(.playback) || reloadsContent {
                updateNowPlayingTemplate()
            }
        }

        func updatePlayingIndicators(in list: ManagedList) {
            let playingTrackID = playingTrackID
            for entry in list.items {
                let isPlaying = entry.row.trackID != nil && entry.row.trackID == playingTrackID
                if entry.item.isPlaying != isPlaying {
                    entry.item.isPlaying = isPlaying
                }
            }
        }
    }

    /// The shared Now Playing template. Play, pause, skipping and the
    /// progress bar come from the player's remote commands and now playing
    /// info; this adds shuffle, repeat, Up Next and the album button.
    extension CarPlayTemplateCoordinator: CPNowPlayingTemplateObserver {
        func configureNowPlaying() {
            let nowPlaying = CPNowPlayingTemplate.shared
            nowPlaying.add(self)
            let shuffleButton = CPNowPlayingShuffleButton { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.provider.toggleShuffle()
                }
            }
            let repeatButton = CPNowPlayingRepeatButton { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.provider.cycleRepeatMode()
                }
            }
            nowPlaying.updateNowPlayingButtons([shuffleButton, repeatButton])
            updateNowPlayingTemplate()
        }

        func updateNowPlayingTemplate() {
            let nowPlaying = CPNowPlayingTemplate.shared
            let hasQueue = playingTrackID != nil
            let hasAlbum = provider.currentAlbumID != nil
            guard nowPlaying.isUpNextButtonEnabled != hasQueue
                || nowPlaying.isAlbumArtistButtonEnabled != hasAlbum
            else {
                return
            }
            AppLog.info(self, "updateNowPlayingTemplate upNext=\(hasQueue) albumButton=\(hasAlbum)")
            nowPlaying.isUpNextButtonEnabled = hasQueue
            nowPlaying.isAlbumArtistButtonEnabled = hasAlbum
        }

        nonisolated func nowPlayingTemplateUpNextButtonTapped(_: CPNowPlayingTemplate) {
            MainActor.assumeIsolated {
                AppLog.info(self, "Up Next tapped")
                pushList(.upNext)
            }
        }

        nonisolated func nowPlayingTemplateAlbumArtistButtonTapped(_: CPNowPlayingTemplate) {
            MainActor.assumeIsolated {
                guard let albumID = provider.currentAlbumID else {
                    AppLog.info(self, "Album button tapped without a library album")
                    return
                }
                AppLog.info(self, "Album button tapped albumID=\(albumID)")
                pushList(.albumDetail(albumID: albumID))
            }
        }
    }
#endif
