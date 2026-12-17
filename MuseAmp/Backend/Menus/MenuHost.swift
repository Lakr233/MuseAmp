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
/// Every song menu comes from here. The providers below stay until the
/// album, artist and playlist menus (phase 3) and the page "…" and Select
/// mode (phase 4) move too.
@MainActor
final class MenuHost {
    let environment: AppEnvironment
    private(set) weak var viewController: UIViewController?
    /// Where this screen's menus show.
    var place: MenuPlace
    let factsSource: MenuFactsSource
    /// Tests resolve deferred items through their own factory.
    var deferredFactory: MenuRenderer.DeferredFactory = MenuRenderer.uncached
    /// How the mini player and Now Playing show lyrics and the queue.
    var onShowLyrics: (() -> Void)?
    var onShowQueue: (() -> Void)?
    /// Opens Go to Album and Go to Artist where the screen has no
    /// navigation stack of its own (Now Playing, the mini player), or does
    /// something first (Search keeps the query).
    var onOpen: ((LibraryNavigator.Destination) -> Void)?
    /// What the queue remembers as the source of a play started here, when
    /// the place alone does not say (an artist page names its artist).
    var playbackSourceProvider: (() -> PlaybackSource)?
    /// Called just before songs leave the library, with the songs: the
    /// playlist page takes their rows out, the album page closes once it
    /// is empty.
    var onDeleteFromLibrary: (([SongRef]) -> Void)?
    /// Called after songs left the library, so the screen reloads.
    var onLibraryChange: (() -> Void)?

    /// True from the moment a long-press menu of this screen shows until
    /// its dismiss animation ended. Lists hold their updates meanwhile.
    private(set) var isShowingContextMenu = false
    /// The open long-press menu's ID when the host made it.
    private(set) var openContextMenu: MenuItemID?
    private var afterContextMenu: [() -> Void] = []

    private let includesExport: Bool
    private let customPerformer: (any MenuPerforming)?

    // MARK: - Providers kept for screens not moved yet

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

    lazy var navigator = LibraryNavigator(
        environment: environment,
        viewController: viewController,
    )

    /// `performer` stands in for the host's own actions in tests.
    init(
        environment: AppEnvironment,
        viewController: UIViewController,
        place: MenuPlace,
        includesExport: Bool = true,
        factsSource: MenuFactsSource? = nil,
        performer: (any MenuPerforming)? = nil,
    ) {
        self.environment = environment
        self.viewController = viewController
        self.place = place
        self.includesExport = includesExport
        self.factsSource = factsSource ?? LiveMenuFactsSource(environment: environment)
        customPerformer = performer
    }

    var performer: any MenuPerforming {
        customPerformer ?? self
    }

    // MARK: - Plans

    func makeRequest(
        _ subject: MenuSubject,
        surface: MenuSurface = .contextMenu,
        playContext: (@MainActor () -> [SongRef])? = nil,
    ) -> MenuRequest {
        MenuRequest(subject: subject, place: place, surface: surface, playContext: playContext)
    }

    /// The menu as values, with the facts as they are now.
    func plan(_ subject: MenuSubject, surface: MenuSurface = .contextMenu) -> MenuPlan {
        let request = makeRequest(subject, surface: surface)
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
    ) -> UIContextMenuConfiguration {
        UIContextMenuConfiguration(
            identifier: MenuItemID(subject, rowKey: rowKey).identifier,
            previewProvider: nil,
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
    ) -> UIMenu {
        let request = makeRequest(subject, surface: surface, playContext: playContext)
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
    ) -> UIMenu {
        UIMenu(children: [deferredFactory { [weak self] completion in
            guard let self, let subject = subject() else {
                completion([])
                return
            }
            let request = makeRequest(subject, surface: .pageButton, playContext: playContext)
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

    /// The page's one top-right button: titled "More", created once and
    /// never replaced.
    func pageButton(_ page: MenuPage) -> UIBarButtonItem {
        let title = String(localized: "More")
        let item = UIBarButtonItem(
            title: title,
            image: UIImage(systemName: "ellipsis.circle"),
            menu: buttonMenu(.page(page)),
        )
        item.accessibilityLabel = title
        item.accessibilityIdentifier = "\(page.identifierPrefix).more"
        return item
    }

    /// The subject's single red action, or nil.
    func trailingSwipe(_ subject: MenuSubject) -> UISwipeActionsConfiguration? {
        let request = makeRequest(subject, surface: .swipe)
        let facts = factsSource.quickFacts(for: request)
        return renderer(for: request, facts: facts)
            .swipeConfiguration(for: MenuPlanner.swipeItem(request, facts: facts))
    }

    func accessibilityActions(
        _ subject: MenuSubject,
        playContext: (@MainActor () -> [SongRef])? = nil,
    ) -> [UIAccessibilityCustomAction] {
        let request = makeRequest(subject, surface: .accessibility, playContext: playContext)
        let facts = factsSource.quickFacts(for: request)
        return renderer(for: request, facts: facts).accessibilityActions(for: MenuPlanner.plan(request, facts: facts))
    }

    /// Gives a row the menu's actions while VoiceOver runs. Reading the
    /// facts costs a query, so rows skip it otherwise.
    func applyAccessibilityActions(
        to view: UIView,
        for subject: MenuSubject,
        playContext: (@MainActor () -> [SongRef])? = nil,
    ) {
        guard UIAccessibility.isVoiceOverRunning else {
            return
        }
        view.accessibilityCustomActions = accessibilityActions(subject, playContext: playContext)
    }

    // MARK: - Performing

    /// Runs a picked item. The facts are read again first: the menu may
    /// have stayed open while a download finished or a song left the
    /// library, and an item no longer shown does nothing. A red action asks
    /// first; Cancel, or an alert torn down by a fold, performs nothing.
    func perform(_ item: MenuPlanItem, request: MenuRequest, facts openedWith: MenuFacts) {
        let facts = factsSource.quickFacts(for: request).merging(openedWith)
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
            playContext: request.playContext?() ?? [],
            performer: performer,
        )
        guard let makeConfirmation = action.confirmation else {
            run(action, invocation)
            return
        }
        guard let viewController else {
            AppLog.warning(self, "perform \(item.action.rawValue) skipped: no view controller to confirm on")
            return
        }
        let confirmation = makeConfirmation(facts, request.subject)
        ConfirmationAlertPresenter.present(
            on: viewController,
            title: confirmation.title,
            message: confirmation.message,
            confirmTitle: confirmation.confirmTitle,
            confirmStyle: .destructive,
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
                    return
                }
                await action.perform(invocation)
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

    /// A queue row's menu names the row by its index. The queue may have
    /// moved while the menu was open (a shuffle, a song taken off), and the
    /// index would then pick another song.
    private func queueStillHolds(_ subject: MenuSubject) -> Bool {
        guard customPerformer == nil, case let .queueItem(index, song) = subject else {
            return true
        }
        let queue = environment.playbackController.latestSnapshot.queue
        return queue.indices.contains(index) && queue[index].id == song.trackID
    }

    private func renderer(for request: MenuRequest, facts: MenuFacts) -> MenuRenderer {
        MenuRenderer(
            deferredFactory: deferredFactory,
            perform: { [weak self] item in
                self?.perform(item, request: request, facts: facts)
            },
            resolvePending: { [weak self] actions in
                guard let self else {
                    return []
                }
                let kinds = Set(actions.flatMap { MenuCatalogue.action($0).needs }).filter(\.isAsync)
                let loaded = await factsSource.facts(kinds, for: request)
                return MenuPlanner.nodes(for: actions, request: request, facts: facts.merging(loaded))
            },
        )
    }
}
