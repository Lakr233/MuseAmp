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

    /// Builds and updates the CarPlay templates: a tab bar with Now Playing,
    /// Albums, Songs, Playlists and, where available, Search, the drill-in
    /// lists, and the shared Now Playing template. Content comes from
    /// `CarPlayLibraryProvider`; this type only turns it into templates.
    @MainActor
    final class CarPlayTemplateCoordinator: NSObject {
        /// The stack depth CarPlay allows audio apps, root included.
        static let maximumTemplateDepth = 5

        enum ListSource: Hashable {
            case nowPlaying
            case albums
            case songs
            case playlists
            case albumDetail(albumID: String)
            case playlistDetail(id: UUID)
            case upNext

            /// Lists of the queue, which change whenever playback moves.
            var followsPlayback: Bool {
                switch self {
                case .nowPlaying, .upNext:
                    true
                case .albums, .songs, .playlists, .albumDetail, .playlistDetail:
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
            let source: ListSource
            weak var template: CPListTemplate?
            var appliedContent: CarPlayListContent?
            /// Plain rows, kept for their playing indicators.
            var items: [(item: CPListItem, row: CarPlayRow)] = []
            var artworkTargets: [ArtworkTarget] = []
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

        /// The tabs use the iPhone tab bar's symbols. From iOS 26 the car's
        /// tab bar draws either a tab's title or its image, never both, so
        /// the tabs there show only their symbols.
        static var tabsShowSymbolsOnly: Bool {
            if #available(iOS 26.0, *) {
                return true
            }
            return false
        }

        /// The iPhone tab bar's symbol for a tab's list. Now Playing has no
        /// tab on iPhone; it takes the symbol of the player's queue.
        static func tabSymbolName(for source: ListSource) -> String? {
            switch source {
            case .nowPlaying: "list.bullet"
            case .albums: "square.stack"
            case .songs: "music.note"
            case .playlists: "music.note.list"
            case .albumDetail, .playlistDetail, .upNext: nil
            }
        }

        func makeTab(_ source: ListSource, title: String) -> CPListTemplate {
            let symbolsOnly = Self.tabsShowSymbolsOnly
            let template = makeListTemplate(for: source, showsTitle: !symbolsOnly)
            if !symbolsOnly {
                template.tabTitle = title
            }
            template.tabImage = Self.tabSymbolName(for: source).flatMap { UIImage(systemName: $0) }
            return template
        }

        func makeTabTemplates() -> [CPTemplate] {
            let nowPlaying = makeTab(.nowPlaying, title: String(localized: "Now Playing"))
            let albums = makeTab(.albums, title: String(localized: "Albums"))
            let songs = makeTab(.songs, title: String(localized: "Songs"))
            let playlists = makeTab(.playlists, title: String(localized: "Playlists"))

            var templates: [CPTemplate] = [nowPlaying, albums, songs, playlists]
            searchTemplate = makeSearchTab()
            if let searchTemplate {
                templates.append(searchTemplate)
            }
            return fittedTabs(templates)
        }

        /// The tabs the car has room for. A tab bar with more than
        /// `maximumTabCount` tabs raises an exception, so the last tabs are
        /// left out: Search first, then the library tabs from the end.
        func fittedTabs(_ templates: [CPTemplate]) -> [CPTemplate] {
            let maximum = max(CPTabBarTemplate.maximumTabCount, 1)
            guard templates.count > maximum else {
                return templates
            }
            AppLog.warning(self, "fittedTabs leaving out \(templates.count - maximum) of \(templates.count) tabs maximumTabCount=\(maximum)")
            let kept = Array(templates.prefix(maximum))
            if let searchTemplate, !kept.contains(where: { $0 === searchTemplate }) {
                self.searchTemplate = nil
            }
            return kept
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
            templates = fittedTabs(templates)
            guard !templates.elementsEqual(tabBarTemplate.templates, by: ===) else { return }
            AppLog.info(self, "updateSearchTab visible=\(searchTemplate != nil)")
            tabBarTemplate.updateTemplates(templates)
        }

        // MARK: - Lists

        func makeListTemplate(for source: ListSource, showsTitle: Bool = true) -> CPListTemplate {
            let content = content(for: source)
            let template = CPListTemplate(title: showsTitle ? content.title : nil, sections: [])
            let list = ManagedList(source: source, template: template)
            managedLists.append(list)
            apply(content, to: list)
            return template
        }

        func content(for source: ListSource) -> CarPlayListContent {
            switch source {
            case .nowPlaying:
                provider.nowPlaying(limits: limits)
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
            var targets: [ArtworkTarget] = []
            let showsHeader = applyHeader(content.header, to: template, targets: &targets)
            var sections: [CPListSection] = []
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

        var artworkPixelSize: CGFloat {
            pixelSize(for: CPListItem.maximumImageSize)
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
            case .playAlbum, .playLibrary, .playPlaylist, .playTracks, .skipToQueueTrack:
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
                if reloadsContent || list.source.followsPlayback {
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
