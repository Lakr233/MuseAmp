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

    /// Builds and updates the CarPlay templates: a tab bar with Albums,
    /// Songs, Playlists and, where available, Search, the drill-in lists,
    /// and the shared Now Playing template. Content comes from
    /// `CarPlayLibraryProvider`; this type only turns it into templates.
    @MainActor
    final class CarPlayTemplateCoordinator: NSObject {
        /// The stack depth CarPlay allows audio apps, root included.
        static let maximumTemplateDepth = 5

        enum ListSource: Hashable {
            case albums
            case songs
            case playlists
            case albumDetail(albumID: String)
            case playlistDetail(id: UUID)
            case upNext
        }

        /// A list template kept in step with its content.
        final class ManagedList {
            let source: ListSource
            weak var template: CPListTemplate?
            var appliedContent: CarPlayListContent?
            var items: [(item: CPListItem, row: CarPlayRow)] = []
            var artworkTask: Task<Void, Never>?

            init(source: ListSource, template: CPListTemplate) {
                self.source = source
                self.template = template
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
        var tabBarTemplate: CPTabBarTemplate?
        var searchTemplate: CPTemplate?
        var searchState = SearchState()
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
                "start maximumItemCount=\(CPListTemplate.maximumItemCount) maximumSectionCount=\(CPListTemplate.maximumSectionCount) maximumTabCount=\(CPTabBarTemplate.maximumTabCount)",
            )
            environment.playbackController.setUIPublishingSuspended(false, for: .carPlay)
            environment.playlistStore.reload()
            artworkLoader.carTraitCollection = interfaceController.carTraitCollection

            let tabBar = CPTabBarTemplate(templates: makeTabTemplates())
            tabBar.delegate = self
            tabBarTemplate = tabBar
            interfaceController.setRootTemplate(tabBar, animated: false) { _, error in
                if let error {
                    AppLog.error(CarPlayTemplateCoordinator.self, "setRootTemplate failed error=\(error)")
                }
            }

            configureNowPlaying()
            observeChanges()
        }

        func stop() {
            refreshTask?.cancel()
            refreshTask = nil
            searchState.cancel()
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

        // MARK: - Tabs

        func makeTabTemplates() -> [CPTemplate] {
            let albums = makeListTemplate(for: .albums)
            albums.tabTitle = String(localized: "Albums")
            albums.tabImage = UIImage(systemName: "square.stack")

            let songs = makeListTemplate(for: .songs)
            songs.tabTitle = String(localized: "Songs")
            songs.tabImage = UIImage(systemName: "music.note")

            let playlists = makeListTemplate(for: .playlists)
            playlists.tabTitle = String(localized: "Playlists")
            playlists.tabImage = UIImage(systemName: "music.note.list")

            var templates: [CPTemplate] = [albums, songs, playlists]
            searchTemplate = makeSearchTab()
            if let searchTemplate {
                templates.append(searchTemplate)
            }
            return templates
        }

        /// Adds or removes the Search tab when the server setting changes,
        /// as the iPhone tab bar does.
        func updateSearchTabIfNeeded() {
            guard let tabBarTemplate else { return }
            guard wantsSearchTab != (searchTemplate != nil) else { return }
            var templates = tabBarTemplate.templates.filter { $0 !== searchTemplate }
            searchTemplate = makeSearchTab()
            if let searchTemplate {
                templates.append(searchTemplate)
            }
            AppLog.info(self, "updateSearchTab visible=\(searchTemplate != nil)")
            tabBarTemplate.updateTemplates(templates)
        }

        // MARK: - Lists

        func makeListTemplate(for source: ListSource) -> CPListTemplate {
            let content = content(for: source)
            let template = CPListTemplate(title: content.title, sections: [])
            let list = ManagedList(source: source, template: template)
            managedLists.append(list)
            apply(content, to: list)
            return template
        }

        func content(for source: ListSource) -> CarPlayListContent {
            switch source {
            case .albums:
                provider.albums(limits: limits)
            case .songs:
                provider.songs(limits: limits)
            case .playlists:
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
            let sections = content.sections.map { section in
                let sectionItems = section.rows.map { row in
                    let item = makeItem(for: row, playingTrackID: playingTrackID)
                    items.append((item, row))
                    return item
                }
                return CPListSection(items: sectionItems, header: section.header, sectionIndexTitle: nil)
            }
            template.updateSections(sections)
            template.emptyViewTitleVariants = content.emptyTitle.map { [$0] } ?? []
            template.emptyViewSubtitleVariants = content.emptySubtitle.map { [$0] } ?? []
            list.appliedContent = content
            list.items = items
            loadArtwork(for: list)
        }

        func makeItem(for row: CarPlayRow, playingTrackID: String?) -> CPListItem {
            let image = artworkLoader.cachedImage(for: row.artwork) ?? artworkLoader.placeholder(for: row.artwork)
            let item = CPListItem(
                text: row.title,
                detailText: row.detail,
                image: image,
                accessoryImage: nil,
                accessoryType: row.opensDetail ? .disclosureIndicator : .none,
            )
            item.playingIndicatorLocation = .trailing
            item.isPlaying = row.trackID != nil && row.trackID == playingTrackID
            item.userInfo = row
            item.handler = { [weak self] _, completion in
                guard let self else {
                    completion()
                    return
                }
                handle(row.action, completion: completion)
            }
            return item
        }

        func loadArtwork(for list: ManagedList) {
            let pending = list.items.filter { entry in
                entry.row.artwork.needsLoading && artworkLoader.cachedImage(for: entry.row.artwork) == nil
            }
            guard !pending.isEmpty else { return }
            let pixelSize = artworkPixelSize
            list.artworkTask = Task { @MainActor [weak self] in
                for entry in pending {
                    guard let self, !Task.isCancelled else { return }
                    guard let image = await artworkLoader.image(for: entry.row.artwork, pixelSize: pixelSize),
                          !Task.isCancelled
                    else {
                        continue
                    }
                    entry.item.setImage(image)
                }
            }
        }

        var artworkPixelSize: CGFloat {
            let scale = max(interfaceController.carTraitCollection.displayScale, 1)
            let size = CPListItem.maximumImageSize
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
            case .skipToQueueIndex:
                Task { @MainActor [weak self] in
                    guard let self else {
                        completion()
                        return
                    }
                    await provider.perform(action)
                    completion()
                    showNowPlaying()
                }
            case .playAlbum, .playLibrary, .playPlaylist, .playTracks:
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
                interfaceController.popToRootTemplate(animated: false) { _, error in
                    if let error {
                        AppLog.error(CarPlayTemplateCoordinator.self, "popToRootTemplate failed error=\(error)")
                    }
                }
            }
            interfaceController.pushTemplate(template, animated: true) { _, error in
                if let error {
                    AppLog.error(CarPlayTemplateCoordinator.self, "pushTemplate failed error=\(error)")
                }
            }
        }

        /// Shows Now Playing, returning to it when it is already on the stack.
        func showNowPlaying() {
            let nowPlaying = CPNowPlayingTemplate.shared
            if interfaceController.topTemplate === nowPlaying {
                return
            }
            if interfaceController.templates.contains(where: { $0 === nowPlaying }) {
                interfaceController.pop(to: nowPlaying, animated: true) { _, error in
                    if let error {
                        AppLog.error(CarPlayTemplateCoordinator.self, "pop to Now Playing failed error=\(error)")
                    }
                }
                return
            }
            push(nowPlaying)
        }

        // MARK: - Updates

        func observeChanges() {
            let center = NotificationCenter.default
            let libraryNames: [Notification.Name] = [.libraryDidSync, .playHistoryDidChange]
            for name in libraryNames {
                notificationTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.scheduleRefresh(.library)
                    }
                })
            }
            notificationTokens.append(center.addObserver(
                forName: .playlistsDidChange,
                object: environment.playlistStore,
                queue: .main,
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleRefresh(.library)
                }
            })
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
                forName: .serverConfigurationDidChange,
                object: nil,
                queue: .main,
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateSearchTabIfNeeded()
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
                if reloadsContent || list.source == .upNext {
                    let content = content(for: list.source)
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

    // MARK: - CPTabBarTemplateDelegate

    extension CarPlayTemplateCoordinator: CPTabBarTemplateDelegate {
        /// Sort order can change on iPhone, so a tab is brought up to date
        /// whenever it is chosen.
        func tabBarTemplate(_: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
            guard let list = managedLists.first(where: { $0.template === selectedTemplate }) else { return }
            let content = content(for: list.source)
            guard content != list.appliedContent else { return }
            apply(content, to: list)
        }
    }
#endif
