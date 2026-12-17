//
//  MenuHost.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import MuseAmpDatabaseKit
import UIKit

/// One per screen: the only way a screen gets a menu. The screen says what
/// the menu is about (subject); the host knows where (place) and builds
/// every surface from the catalogue through the planner and the renderer:
/// long-press, the page's "…", button menus, swipes and VoiceOver actions.
///
/// Every song, album, artist, playlist, page and selection menu comes from
/// here, and so does every action they run (design rule 5608): screens say
/// what is on screen and carry out only their own state (`MenuPageHandling`).
@MainActor
final class MenuHost {
    let environment: AppEnvironment
    /// The app's player, unless a test hands in its own.
    let playbackController: PlaybackController
    private(set) weak var viewController: UIViewController?
    /// Where this screen's menus show.
    var place: MenuPlace
    let factsSource: MenuFactsSource
    /// Tests resolve deferred items through their own factory.
    var deferredFactory: MenuRenderer.DeferredFactory = MenuRenderer.uncached
    /// How long Delete from Library waits for the size of the files it
    /// removes before it asks without it.
    var freedBytesTimeout: Duration = .milliseconds(300)
    /// How long a deferred item, or a pick that reads a list's songs,
    /// waits for its facts (the server, for a server album) before it
    /// gives up: the item shows nothing, the pick does nothing.
    var factsTimeout: Duration = .seconds(10)
    /// How the mini player and Now Playing show lyrics and the queue.
    var onShowLyrics: (() -> Void)?
    var onShowQueue: (() -> Void)?
    /// Opens Go to Album and Go to Artist where the screen does something
    /// first (Search keeps the query). Now Playing and the mini player need
    /// none: the navigator opens from the root there.
    var onOpen: ((LibraryNavigator.Destination) -> Void)?
    /// What the queue remembers as the source of a play started here, when
    /// the place alone does not say (an artist page names its artist).
    var playbackSourceProvider: (() -> PlaybackSource)?
    /// Called just before songs leave the library, with the songs: the
    /// album page closes once it is empty.
    var onDeleteFromLibrary: (([SongRef]) -> Void)?
    /// Called after songs left the library, so the screen reloads.
    var onLibraryChange: (() -> Void)?
    /// The last Delete from Library, from its confirm until the queue and
    /// the screen followed; tests wait on it.
    var lastDeletion: Task<Void, Never>?
    /// How many times the screen reported its selection changed; only
    /// iOS 16 VoiceOver acts on it, so tests count it.
    private(set) var selectionChangeCount = 0
    /// The row a share sheet points at on iPad; the page's "…" or the
    /// screen's view when nil.
    var shareAnchor: ((MenuSubject) -> UIView?)?
    /// Stands in for the host's drop verbs in tests (`MenuHost+Drag`).
    var dropPerformerOverride: (any MenuDropPerforming)?
    /// Imports `.musiclist` files dropped where no playlist takes them; the
    /// app window shows the playlist it made. It calls the closure it is
    /// given once the last file's import is done with. The host's own
    /// importer when nil.
    var onImportPlaylistFiles: (([URL], @escaping @MainActor () -> Void) -> Void)?
    /// The screen behind the page's "…" and Select mode: its facts, its
    /// songs and its own commands.
    weak var pageHandler: MenuPageHandling? {
        didSet {
            (factsSource as? LiveMenuFactsSource)?.page = pageHandler
        }
    }

    /// The bar button a share sheet from the page's "…" or the selection's
    /// points at on iPad: the one on screen.
    var barButtonAnchor: UIBarButtonItem? {
        place.isSelecting ? selectionBarButton ?? pageBarButton : pageBarButton
    }

    private weak var pageBarButton: UIBarButtonItem?
    private weak var selectionBarButton: UIBarButtonItem?

    /// In Select mode a row's VoiceOver actions are the selection's when
    /// the row is selected, and none when it is not, as its long-press
    /// (plan §4.8). The screen tells which selection a row is part of.
    var selectionForRow: (@MainActor (UIView) -> MenuSelection?)?

    /// True from the moment a long-press menu of this screen shows until
    /// its dismiss animation ended. Lists hold their updates meanwhile.
    private(set) var isShowingContextMenu = false
    /// The open long-press menu's ID when the host made it.
    private(set) var openContextMenu: MenuItemID?
    private var afterContextMenu: [() -> Void] = []
    /// iOS 16 has no lazy custom actions: rows given VoiceOver actions, so
    /// they get them when VoiceOver starts.
    private let accessibilityRows = NSMapTable<UIView, AccessibilityRow>.weakToStrongObjects()
    private nonisolated(unsafe) var voiceOverObserver: NSObjectProtocol?

    private let includesExport: Bool
    private let customPerformer: (any MenuPerforming)?

    // MARK: - Presenters

    lazy var export = SongExportPresenter(
        viewController: viewController,
        lyricsStore: environment.lyricsCacheStore,
        locations: environment.paths,
        apiClient: environment.apiClient,
        libraryDatabase: environment.libraryDatabase,
    )

    lazy var playlistTransfer = PlaylistTransferCoordinator(
        viewController: viewController,
        environment: environment,
    )

    lazy var navigator = LibraryNavigator(
        environment: environment,
        viewController: viewController,
    )

    lazy var audioImport = viewController.map { viewController in
        AudioImportPresenter(viewController: viewController, importer: environment.audioFileImporter)
    }

    /// `performer` stands in for the host's own actions in tests, and
    /// `playbackController` for the app's player.
    init(
        environment: AppEnvironment,
        viewController: UIViewController,
        place: MenuPlace,
        includesExport: Bool = true,
        factsSource: MenuFactsSource? = nil,
        performer: (any MenuPerforming)? = nil,
        playbackController: PlaybackController? = nil,
    ) {
        self.environment = environment
        self.viewController = viewController
        self.place = place
        self.includesExport = includesExport
        self.factsSource = factsSource ?? LiveMenuFactsSource(environment: environment)
        customPerformer = performer
        self.playbackController = playbackController ?? environment.playbackController
    }

    deinit {
        if let voiceOverObserver {
            NotificationCenter.default.removeObserver(voiceOverObserver)
        }
    }

    var performer: any MenuPerforming {
        customPerformer ?? self
    }

    // MARK: - Plans

    func makeRequest(
        _ subject: MenuSubject,
        surface: MenuSurface = .contextMenu,
        playContext: (@MainActor () -> [SongRef])? = nil,
        knownSongs: (@MainActor () -> [SongRef]?)? = nil,
    ) -> MenuRequest {
        MenuRequest(
            subject: subject,
            place: place,
            surface: surface,
            playContext: playContext,
            knownSongs: knownSongs,
        )
    }

    /// The menu as values, with the facts as they are now.
    func plan(
        _ subject: MenuSubject,
        surface: MenuSurface = .contextMenu,
        knownSongs: (@MainActor () -> [SongRef]?)? = nil,
    ) -> MenuPlan {
        let request = makeRequest(subject, surface: surface, knownSongs: knownSongs)
        return MenuPlanner.plan(request, facts: factsSource.quickFacts(for: request))
    }

    // MARK: - Surfaces

    /// A long-press menu, planned when it opens. Its identifier is the
    /// subject, or `rowKey` (the data source's item ID) where one subject
    /// can show on two rows; never an index path.
    func contextMenu(
        _ subject: MenuSubject,
        rowKey: String? = nil,
        playContext: (@MainActor () -> [SongRef])? = nil,
        previewProvider: UIContextMenuContentPreviewProvider? = nil,
    ) -> UIContextMenuConfiguration {
        UIContextMenuConfiguration(
            identifier: MenuItemID(subject, rowKey: rowKey).identifier,
            previewProvider: previewProvider,
        ) { [weak self] _ in
            self?.menu(for: subject, playContext: playContext)
        }
    }

    // MARK: - Open and close

    /// From the table's `willDisplayContextMenu`.
    func contextMenuWillDisplay(_ configuration: UIContextMenuConfiguration? = nil) {
        isShowingContextMenu = true
        openContextMenu = configuration.flatMap { MenuItemID(identifier: $0.identifier) }
    }

    /// Closes the open menu of a row that a held update takes away, such
    /// as a song deleted elsewhere: its menu would act on a row no longer
    /// listed (plan §8.1).
    func dismissContextMenu(in tableView: UITableView, ifRowIsGone isListed: (String) -> Bool) {
        guard isShowingContextMenu, let rowKey = openContextMenu?.rowKey, !isListed(rowKey) else {
            return
        }
        tableView.contextMenuInteraction?.dismissMenu()
    }

    /// The same for a collection view, such as the sidebar.
    func dismissContextMenu(in collectionView: UICollectionView, ifRowIsGone isListed: (String) -> Bool) {
        guard isShowingContextMenu, let rowKey = openContextMenu?.rowKey, !isListed(rowKey) else {
            return
        }
        collectionView.contextMenuInteraction?.dismissMenu()
    }

    /// From the table's `willEndContextMenuInteraction`: the menu counts as
    /// open until its dismiss animation ends.
    func contextMenuWillEnd(animator: (any UIContextMenuInteractionAnimating)?) {
        guard let animator else {
            contextMenuDidClose()
            return
        }
        animator.addCompletion { [weak self] in
            self?.contextMenuDidClose()
        }
    }

    /// Runs `work` now, or once the open long-press menu has gone.
    func afterContextMenuCloses(_ work: @escaping () -> Void) {
        guard isShowingContextMenu else {
            work()
            return
        }
        afterContextMenu.append(work)
    }

    /// Lets held updates and waiting removals through when the screen
    /// goes away or changes size with a menu open, should the menu's end
    /// never arrive (review L4). A later end finds nothing left to run.
    func releaseContextMenuHold() {
        guard isShowingContextMenu else {
            return
        }
        AppLog.info(self, "releaseContextMenuHold: the screen changed with a menu open")
        contextMenuDidClose()
    }

    private func contextMenuDidClose() {
        isShowingContextMenu = false
        openContextMenu = nil
        let work = afterContextMenu
        afterContextMenu = []
        for item in work {
            item()
        }
    }

    /// The preview for a long-press menu from `contextMenu`. `locate` finds
    /// the subject's current row.
    func preview(
        for configuration: UIContextMenuConfiguration,
        in tableView: UITableView,
        locate: ((MenuItemID) -> IndexPath?)? = nil,
    ) -> UITargetedPreview? {
        MenuPreview.targetedPreview(for: configuration, in: tableView, locate: locate)
    }

    func menu(
        for subject: MenuSubject,
        surface: MenuSurface = .contextMenu,
        playContext: (@MainActor () -> [SongRef])? = nil,
        knownSongs: (@MainActor () -> [SongRef]?)? = nil,
    ) -> UIMenu {
        let request = makeRequest(subject, surface: surface, playContext: playContext, knownSongs: knownSongs)
        let facts = factsSource.quickFacts(for: request)
        return renderer(for: request, facts: facts).menu(for: MenuPlanner.plan(request, facts: facts))
    }

    /// A menu for a button (Now Playing "…"). Its single root element is
    /// deferred and uncached, so the button keeps one menu that is planned
    /// again each time it opens.
    func buttonMenu(
        _ subject: MenuSubject,
        playContext: (@MainActor () -> [SongRef])? = nil,
    ) -> UIMenu {
        buttonMenu(subject: { subject }, playContext: playContext)
    }

    /// The same for a subject read when the menu opens, such as the song
    /// playing now. Nil shows an empty menu.
    func buttonMenu(
        subject: @escaping @MainActor () -> MenuSubject?,
        playContext: (@MainActor () -> [SongRef])? = nil,
        knownSongs: (@MainActor () -> [SongRef]?)? = nil,
    ) -> UIMenu {
        UIMenu(children: [deferredFactory { [weak self] completion in
            guard let self, let subject = subject() else {
                completion([])
                return
            }
            let request = makeRequest(subject, surface: .pageButton, playContext: playContext, knownSongs: knownSongs)
            let facts = factsSource.quickFacts(for: request)
            let plan = MenuPlanner.plan(request, facts: facts)
            let sections = renderer(for: request, facts: facts).sections(for: plan)
            completion(Self.headed(sections, by: plan.header))
        }])
    }

    /// A deferred element cannot title the menu it sits in, and UIKit does
    /// not show the title of an inline menu that holds only inline menus,
    /// so the header titles the first section.
    static func headed(_ sections: [UIMenuElement], by header: String?) -> [UIMenuElement] {
        guard let header, !header.isEmpty, let first = sections.first as? UIMenu else {
            return sections
        }
        return [UIMenu(title: header, options: first.options, children: first.children)] + sections.dropFirst()
    }

    /// The album page header's artist links (plan §8.2): with several, one
    /// entry each, opened by a tap; then Copy, the catalogue's, for a long
    /// press. Each entry opens through `open`.
    static func linksMenu(
        _ links: [(title: String, open: () -> Void)],
        copying text: String,
    ) -> UIMenu {
        let copyAction = UIAction(
            title: String(localized: "Copy"),
            image: UIImage(systemName: "square.on.square"),
        ) { _ in
            UIPasteboard.general.string = text
        }
        guard links.count > 1 else {
            return UIMenu(children: [copyAction])
        }
        let entries = links.map { link in
            UIAction(title: link.title, image: UIImage(systemName: ArtistMenuProvider.symbol)) { _ in link.open() }
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: entries), copyAction])
    }

    /// Gives a button the menu the host made for it (Now Playing "…" and
    /// its title), kept in the order it was planned so the header and Like
    /// stay on top when the menu opens upward.
    static func show(_ menu: UIMenu?, on button: UIButton) {
        button.preferredMenuElementOrder = .fixed
        button.menu = menu
    }

    /// The page's one top-right button: titled "More", created once and
    /// never replaced; its menu is planned each time it opens (plan §5).
    /// The album, artist and playlist pages show their subject's menu;
    /// `knownSongs` are the songs the page shows already.
    /// `subject` reads the page's subject when it changes after the button
    /// was made (an album page learns its album).
    func pageButton(
        _ page: MenuPage,
        subject: (@MainActor () -> MenuSubject?)? = nil,
        knownSongs: (@MainActor () -> [SongRef]?)? = nil,
    ) -> UIBarButtonItem {
        let fixed = page.listSubject ?? .page(page)
        let item = Self.barButton(
            title: String(localized: "More"),
            identifier: "\(page.identifierPrefix).more",
            menu: buttonMenu(subject: subject ?? { fixed }, knownSongs: knownSongs),
        )
        item.keepsOutOfOverflow()
        pageBarButton = item
        return item
    }

    /// Select mode's trailing "…", titled "Selection Actions": the menu of
    /// what is selected when it opens, or Select All with nothing selected
    /// (plan §4.8).
    func selectionButton(
        _ page: MenuPage,
        selection: @escaping @MainActor () -> MenuSelection?,
    ) -> UIBarButtonItem {
        let item = Self.barButton(
            title: String(localized: "Selection Actions"),
            identifier: "\(page.identifierPrefix).selectionActions",
            menu: buttonMenu(subject: { selection().map(MenuSubject.selection) }),
        )
        item.keepsOutOfOverflow()
        selectionBarButton = item
        return item
    }

    /// Select mode's leading Done, in the system's done style; it ends
    /// Select mode through the page (plan §5). Titled, with the checkmark
    /// the system's Done shows, so VoiceOver and a vertical bar's overflow
    /// name it (§9.2).
    func doneButton(_ page: MenuPage) -> UIBarButtonItem {
        let item = UIBarButtonItem(
            title: String(localized: "Done"),
            image: UIImage(systemName: "checkmark"),
            primaryAction: UIAction { [weak self] _ in
                self?.pageCommand(.endSelecting)
            },
        )
        item.style = .done
        item.accessibilityIdentifier = "\(page.identifierPrefix).done"
        // The only way out of Select mode stays on a short bar (L5).
        item.keepsOutOfOverflow()
        return item
    }

    /// Title and symbol: a Duo vertical bar shows the symbol, its overflow
    /// both (plan §9.2).
    private static func barButton(title: String, identifier: String, menu: UIMenu) -> UIBarButtonItem {
        let item = UIBarButtonItem(title: title, image: UIImage(systemName: "ellipsis.circle"), menu: menu)
        item.accessibilityLabel = title
        item.accessibilityIdentifier = identifier
        return item
    }

    /// The selection's menu on a long-press of a selected row in Select
    /// mode; an unselected row shows none (plan §8.1). `rowKey` is the
    /// pressed row, so the preview finds it.
    func selectionContextMenu(_ selection: MenuSelection, rowKey: String) -> UIContextMenuConfiguration {
        contextMenu(.selection(selection), rowKey: rowKey)
    }

    /// The subject's single red action, or nil.
    func trailingSwipe(_ subject: MenuSubject) -> UISwipeActionsConfiguration? {
        let request = makeRequest(subject, surface: .swipe)
        let facts = factsSource.quickFacts(for: request)
        return renderer(for: request, facts: facts)
            .swipeConfiguration(for: MenuPlanner.swipeItem(request, facts: facts))
    }

    /// A row with no swipe. An empty configuration, not nil: nil lets the
    /// system offer its own Delete on a row that can be edited (§8.5).
    static var noSwipe: UISwipeActionsConfiguration {
        UISwipeActionsConfiguration(actions: [])
    }

    func accessibilityActions(
        _ subject: MenuSubject,
        playContext: (@MainActor () -> [SongRef])? = nil,
    ) -> [UIAccessibilityCustomAction] {
        let request = makeRequest(subject, surface: .accessibility, playContext: playContext)
        let facts = factsSource.quickFacts(for: request)
        return renderer(for: request, facts: facts).accessibilityActions(for: MenuPlanner.plan(request, facts: facts))
    }

    /// Gives a row the menu's actions for VoiceOver, Switch Control and
    /// Voice Control. They are planned each time one of them asks, so a
    /// row set up before VoiceOver started has them, Like reads Unlike
    /// right after it was picked, and setting up a row reads no facts
    /// (review M2). Rows without a subject call it with nil.
    func applyAccessibilityActions(
        to view: UIView,
        for subject: MenuSubject?,
        playContext: (@MainActor () -> [SongRef])? = nil,
    ) {
        if #available(iOS 17.0, *) {
            view.accessibilityCustomActionsBlock = accessibilityActionsBlock(for: subject, in: view, playContext: playContext)
            return
        }
        guard let subject else {
            accessibilityRows.removeObject(forKey: view)
            view.accessibilityCustomActions = nil
            return
        }
        let row = AccessibilityRow(subject: subject, playContext: playContext)
        accessibilityRows.setObject(row, forKey: view)
        observeVoiceOverIfNeeded()
        if UIAccessibility.isVoiceOverRunning {
            view.accessibilityCustomActions = rowAccessibilityActions(subject, in: view, playContext: playContext)
        }
    }

    /// A row's actions, or in Select mode the selection's (`selectionForRow`).
    private func rowAccessibilityActions(
        _ subject: MenuSubject,
        in view: UIView?,
        playContext: (@MainActor () -> [SongRef])?,
    ) -> [UIAccessibilityCustomAction] {
        guard place.isSelecting, let selectionForRow else {
            return accessibilityActions(subject, playContext: playContext)
        }
        guard let view, let selection = selectionForRow(view) else {
            return []
        }
        return accessibilityActions(.selection(selection))
    }

    /// Select mode began or ended, or the selection changed: iOS 16 rows
    /// on screen get their actions again (later versions ask each time).
    func selectionDidChange() {
        selectionChangeCount += 1
        refreshAccessibilityRows()
    }

    /// The block a row hands to accessibility: it plans the actions each
    /// time it is called, with the facts as they are then.
    @available(iOS 17.0, *)
    func accessibilityActionsBlock(
        for subject: MenuSubject?,
        in view: UIView? = nil,
        playContext: (@MainActor () -> [SongRef])? = nil,
    ) -> AXCustomActionsReturnBlock? {
        subject.map { subject in
            { [weak self, weak view] in
                // Accessibility asks on the main thread.
                MainActor.assumeIsolated {
                    self?.rowAccessibilityActions(subject, in: view, playContext: playContext) ?? []
                }
            }
        }
    }

    /// iOS 16: the rows on screen get their actions once VoiceOver starts.
    private func observeVoiceOverIfNeeded() {
        guard voiceOverObserver == nil else {
            return
        }
        voiceOverObserver = NotificationCenter.default.addObserver(
            forName: UIAccessibility.voiceOverStatusDidChangeNotification,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshAccessibilityRows()
            }
        }
    }

    /// Plans the rows on screen again: when VoiceOver starts, and after a
    /// pick (Like reads Unlike). Off screen rows wait for their next setup.
    private func refreshAccessibilityRows() {
        guard UIAccessibility.isVoiceOverRunning else {
            return
        }
        for view in accessibilityRows.keyEnumerator().allObjects.compactMap({ $0 as? UIView }) where view.window != nil {
            guard let row = accessibilityRows.object(forKey: view) else {
                continue
            }
            view.accessibilityCustomActions = rowAccessibilityActions(row.subject, in: view, playContext: row.playContext)
        }
    }

    // MARK: - Performing

    /// Runs a picked item. The facts are read again first: the menu may
    /// have stayed open while a download finished or a song left the
    /// library, and an item no longer shown does nothing. A red action asks
    /// first; Cancel, or an alert torn down by a fold, performs nothing.
    func perform(_ item: MenuPlanItem, request: MenuRequest, facts openedWith: MenuFacts) {
        let facts = factsSource.quickFacts(for: request).merging(openedWith)
        // An album's or an artist's songs are read when an item that acts
        // on them is picked, if the menu did not read them.
        let missing = Self.kindsToLoad(before: item.action, request: request).subtracting(facts.loaded)
        guard missing.isEmpty else {
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let loaded = await loadFacts(missing, for: request) else {
                    AppLog.warning(self, "perform \(item.action.rawValue) skipped: facts did not load in time")
                    return
                }
                perform(item, request: request, checkedFacts: facts.merging(loaded))
            }
            return
        }
        perform(item, request: request, checkedFacts: facts)
    }

    /// What `perform` reads before acting: the action's own needs and,
    /// for an action on a list's songs, the songs.
    static func kindsToLoad(before id: MenuActionID, request: MenuRequest) -> Set<FactKind> {
        let action = MenuCatalogue.action(id)
        var kinds = action.needs(for: request.subject)
        if action.readsListSongs, request.subject.readsSongsAsFact {
            kinds.formUnion([.songs, .downloaded])
        }
        // Adding an album adds the server's track list when it knows the
        // album, from a row as from its page (review-p3 L2).
        if MenuAction.addsAlbumTracks(id), case let .album(album) = request.subject, album.id.isCatalogID {
            kinds.insert(.serverTracks)
        }
        return kinds
    }

    private func perform(_ item: MenuPlanItem, request: MenuRequest, checkedFacts facts: MenuFacts) {
        guard Self.isOffered(MenuPlanner.node(for: item.action, request: request, facts: facts)) else {
            AppLog.info(self, "perform \(item.action.rawValue) skipped: no longer offered")
            return
        }
        let action = MenuCatalogue.action(item.action)
        let invocation = MenuInvocation(
            action: item.action,
            subject: request.subject,
            place: request.place,
            argument: item.argument,
            facts: facts,
            playContext: { request.playContext?() ?? [] },
            performer: performer,
        )
        guard let makeConfirmation = action.confirmation else {
            run(action, invocation)
            return
        }
        guard viewController != nil else {
            AppLog.warning(self, "perform \(item.action.rawValue) skipped: no view controller to confirm on")
            return
        }
        // Deleting more than one song tells the space it frees, measured
        // from the files; a slow read does not hold the alert back.
        if MenuAction.measuresFreedBytes(item.action, facts, request.subject), !facts.loaded.contains(.freedBytes) {
            let songs = MenuAction.songsToDelete(facts, request.subject)
            Task { @MainActor [weak self] in
                guard let self else { return }
                var measured = facts
                if let bytes = await fileBytes(of: songs, within: freedBytesTimeout) {
                    measured.freedBytes = bytes
                    measured.loaded.insert(.freedBytes)
                }
                confirm(action, invocation, confirmation: makeConfirmation(measured, request.subject))
            }
            return
        }
        confirm(action, invocation, confirmation: makeConfirmation(facts, request.subject))
    }

    /// The files' size, or nil when it is not read within `limit`. The
    /// read that loses the race is cancelled (review-p4 L3).
    private func fileBytes(of songs: [SongRef], within limit: Duration) async -> Int64? {
        let source = factsSource
        return await withCheckedContinuation { continuation in
            let answer = SingleAnswer(continuation)
            answer.racers = [
                Task { @MainActor in
                    let bytes = await source.fileBytes(of: songs)
                    answer.give(bytes)
                },
                Task { @MainActor in
                    try? await Task.sleep(for: limit)
                    answer.give(nil)
                },
            ]
        }
    }

    /// Asks on the screen the pick came from, while it is still shown: a
    /// page closed while the size was measured gets no alert (L3).
    private func confirm(_ action: MenuAction, _ invocation: MenuInvocation, confirmation: MenuConfirmation) {
        guard let viewController, viewController.viewIfLoaded?.window != nil else {
            AppLog.warning(self, "perform \(action.id.rawValue) skipped: no view controller on screen to confirm on")
            return
        }
        ConfirmationAlertPresenter.present(
            on: viewController,
            title: confirmation.title,
            message: confirmation.message,
            confirmTitle: confirmation.confirmTitle,
            confirmStyle: confirmation.isDestructive ? .destructive : .default,
        ) { [weak self] in
            self?.run(action, invocation)
        }
    }

    /// An action that changes the rows under the menu waits until the
    /// menu has gone, so the dismiss preview finds its row (a queue row
    /// leaves after the menu closes, as before).
    private func run(_ action: MenuAction, _ invocation: MenuInvocation) {
        AppLog.info(self, "perform \(action.id.rawValue)")
        // The invocation holds the performer (this host) until it ran.
        let start = {
            Task { @MainActor in
                guard self.queueStillHolds(invocation.subject) else {
                    AppLog.info(self, "perform \(action.id.rawValue) skipped: the queue changed under the menu")
                    PlaybackFeedbackPresenter.presentQueueMoved(
                        title: action.title(invocation.facts, invocation.subject),
                    )
                    return
                }
                await action.perform(invocation)
                if #unavailable(iOS 17.0) {
                    self.refreshAccessibilityRows()
                }
            }
        }
        if MenuCatalogue.waitsForMenuToClose.contains(action.id) {
            afterContextMenuCloses { _ = start() }
        } else {
            _ = start()
        }
    }

    /// Shown and enabled; an item still waiting for its facts counts.
    private static func isOffered(_ node: MenuPlanNode?) -> Bool {
        switch node {
        case nil:
            false
        case let .item(item):
            !item.isDisabled
        case .submenu, .pending:
            true
        }
    }

    /// A tap on a row that has actions but nothing to open (a download):
    /// the first of `actions` its menu offers now, carried out as if picked,
    /// its alert included. Downloads taps Retry Download or Allow Cellular
    /// Download this way, so the tap and the menu do the same (L3).
    @discardableResult
    func performFirstOffered(
        _ actions: [MenuActionID],
        on subject: MenuSubject,
        knownSongs: (@MainActor () -> [SongRef]?)? = nil,
    ) -> Bool {
        let request = makeRequest(subject, knownSongs: knownSongs)
        let facts = factsSource.quickFacts(for: request)
        for id in actions {
            switch MenuPlanner.node(for: id, request: request, facts: facts) {
            case let .item(item) where !item.isDisabled:
                perform(item, request: request, facts: facts)
                return true
            case .pending:
                // An artist's Play waits for its songs, as in its menu.
                Task { @MainActor [weak self] in
                    await self?.performWhenLoaded(id, request: request, facts: facts)
                }
                return true
            default:
                continue
            }
        }
        return false
    }

    private func performWhenLoaded(_ id: MenuActionID, request: MenuRequest, facts: MenuFacts) async {
        let kinds = MenuCatalogue.action(id).needs(for: request.subject).subtracting(facts.loaded)
        guard let loaded = await loadFacts(kinds, for: request) else {
            AppLog.warning(self, "perform \(id.rawValue) skipped: facts did not load in time")
            return
        }
        let facts = facts.merging(loaded)
        guard case let .item(item)? = MenuPlanner.node(for: id, request: request, facts: facts), !item.isDisabled else {
            AppLog.info(self, "perform \(id.rawValue) skipped: not offered once loaded")
            return
        }
        perform(item, request: request, facts: facts)
    }

    /// A queue row as a menu subject: the song the queue holds at that
    /// index now, or nil when the row shows another song (the list is a
    /// step behind the player).
    func queueItemSubject(at index: Int, trackID: String) -> MenuSubject? {
        let queue = playbackController.latestSnapshot.queue
        guard queue.indices.contains(index), queue[index].id == trackID else {
            return nil
        }
        return .queueItem(index: index, song: SongRef(queue[index]))
    }

    /// A queue row's menu names the row by its index. The queue may have
    /// moved while the menu was open (a shuffle, a song taken off), and the
    /// index would then pick another song.
    private func queueStillHolds(_ subject: MenuSubject) -> Bool {
        guard case let .queueItem(index, song) = subject else {
            return true
        }
        return factsSource.queueHolds(song.trackID, at: index)
    }

    /// The facts, or nil when they take longer than `factsTimeout`.
    func loadFacts(_ kinds: Set<FactKind>, for request: MenuRequest) async -> MenuFacts? {
        let source = factsSource
        let timeout = factsTimeout
        return await withCheckedContinuation { continuation in
            let once = MenuFactsOnce(continuation)
            let load = Task { @MainActor in
                let facts = await source.facts(kinds, for: request)
                once.finish(facts)
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                if once.finish(nil) {
                    AppLog.warning("MenuHost", "facts \(kinds.count) kinds timed out")
                    load.cancel()
                }
            }
        }
    }

    private func renderer(for request: MenuRequest, facts: MenuFacts) -> MenuRenderer {
        // What the menu knows: deferred items add what they loaded, so a
        // pick from one of them acts on the facts it was shown with.
        let known = MenuFactsBox(facts)
        return MenuRenderer(
            deferredFactory: deferredFactory,
            perform: { [weak self] item in
                self?.perform(item, request: request, facts: known.facts)
            },
            resolvePending: { [weak self] actions in
                guard let self else {
                    return []
                }
                let kinds = Set(actions.flatMap { MenuCatalogue.action($0).needs(for: request.subject) })
                    .subtracting(known.facts.loaded)
                if !kinds.isEmpty {
                    guard let loaded = await loadFacts(kinds, for: request) else {
                        return []
                    }
                    known.facts = known.facts.merging(loaded)
                }
                // An item still waiting (a fact that failed to load) shows
                // nothing rather than another loading row.
                return MenuPlanner.nodes(for: actions, request: request, facts: known.facts).filter { node in
                    if case .pending = node {
                        return false
                    }
                    return true
                }
            },
        )
    }
}

/// A row given VoiceOver actions on iOS 16, kept to refresh it.
@MainActor
private final class AccessibilityRow {
    let subject: MenuSubject
    let playContext: (@MainActor () -> [SongRef])?

    init(subject: MenuSubject, playContext: (@MainActor () -> [SongRef])?) {
        self.subject = subject
        self.playContext = playContext
    }
}

/// The facts a menu has so far, shared by its deferred items.
@MainActor
private final class MenuFactsBox {
    var facts: MenuFacts

    init(_ facts: MenuFacts) {
        self.facts = facts
    }
}

/// Resumes a continuation once: with the facts, or with nil on timeout.
@MainActor
private final class MenuFactsOnce {
    private var continuation: CheckedContinuation<MenuFacts?, Never>?

    init(_ continuation: CheckedContinuation<MenuFacts?, Never>) {
        self.continuation = continuation
    }

    @discardableResult
    func finish(_ facts: MenuFacts?) -> Bool {
        guard let continuation else {
            return false
        }
        self.continuation = nil
        continuation.resume(returning: facts)
        return true
    }
}

/// Resumes a continuation with the first answer given; later ones are
/// dropped.
@MainActor
private final class SingleAnswer<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    /// The tasks racing to answer; the first answer cancels the rest.
    var racers: [Task<Void, Never>] = []

    func give(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
        racers.forEach { $0.cancel() }
        racers = []
    }
}
