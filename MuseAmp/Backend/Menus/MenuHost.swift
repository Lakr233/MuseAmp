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
/// Grown from `MediaMenuDependencies`; the providers below stay until the
/// screens that use them move to the subject API.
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
    /// Called after songs left the library, so the screen reloads.
    var onLibraryChange: (() -> Void)?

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

    lazy var songContext = SongContextMenuProvider(
        playlistMenuProvider: playlist,
        exportPresenter: includesExport ? export : nil,
        lyricsReloadService: environment.lyricsReloadService,
        viewController: viewController,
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
    /// subject, never an index path.
    func contextMenu(
        _ subject: MenuSubject,
        playContext: (@MainActor () -> [SongRef])? = nil,
    ) -> UIContextMenuConfiguration {
        UIContextMenuConfiguration(
            identifier: MenuItemID(subject).identifier,
            previewProvider: nil,
        ) { [weak self] _ in
            self?.menu(for: subject, playContext: playContext)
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
        UIMenu(children: [deferredFactory { [weak self] completion in
            guard let self else {
                completion([])
                return
            }
            let request = makeRequest(subject, surface: .pageButton, playContext: playContext)
            let facts = factsSource.quickFacts(for: request)
            let plan = MenuPlanner.plan(request, facts: facts)
            let sections = renderer(for: request, facts: facts).sections(for: plan)
            completion([UIMenu(title: plan.header ?? "", options: .displayInline, children: sections)])
        }])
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

    // MARK: - Performing

    /// Runs a picked item. A red action asks first; Cancel, or an alert
    /// torn down by a fold, performs nothing.
    func perform(_ item: MenuPlanItem, request: MenuRequest, facts: MenuFacts) {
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

    private func run(_ action: MenuAction, _ invocation: MenuInvocation) {
        AppLog.info(self, "perform \(action.id.rawValue)")
        Task { @MainActor in
            await action.perform(invocation)
        }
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
