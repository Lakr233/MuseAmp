//
//  MenuRenderer.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

/// Draws a plan as UIKit menus, swipe actions and VoiceOver actions. It
/// decides nothing: every title, symbol and colour comes from the plan.
@MainActor
struct MenuRenderer {
    typealias DeferredCompletion = ([UIMenuElement]) -> Void
    typealias DeferredProvider = (@escaping DeferredCompletion) -> Void
    /// Makes the element that stands for pending items. Tests pass their
    /// own to resolve the items without a menu on screen.
    typealias DeferredFactory = (@escaping DeferredProvider) -> UIMenuElement

    /// The app's factory: uncached, so the items are read every time the
    /// menu opens (lint rule `no-deferred-menu-cached`).
    static let uncached: DeferredFactory = { provider in
        UIDeferredMenuElement.uncached(provider)
    }

    var deferredFactory: DeferredFactory
    /// Runs a picked item.
    var perform: (MenuPlanItem) -> Void
    /// Loads the async facts these pending actions need and plans them.
    var resolvePending: ([MenuActionID]) async -> [MenuPlanNode]

    init(
        deferredFactory: @escaping DeferredFactory = MenuRenderer.uncached,
        perform: @escaping (MenuPlanItem) -> Void,
        resolvePending: @escaping ([MenuActionID]) async -> [MenuPlanNode] = { _ in [] },
    ) {
        self.deferredFactory = deferredFactory
        self.perform = perform
        self.resolvePending = resolvePending
    }

    // MARK: - Menus

    /// The whole menu: the header as its title, each section inline.
    func menu(for plan: MenuPlan) -> UIMenu {
        UIMenu(title: plan.header ?? "", children: sections(for: plan))
    }

    func sections(for plan: MenuPlan) -> [UIMenuElement] {
        plan.sections.map { section in
            UIMenu(options: .displayInline, children: elements(for: section))
        }
    }

    /// Items in order. Neighbouring pending items share one deferred
    /// element.
    func elements(for nodes: [MenuPlanNode]) -> [UIMenuElement] {
        var elements: [UIMenuElement] = []
        var pending: [MenuActionID] = []
        for node in nodes {
            if case let .pending(id, _) = node {
                pending.append(id)
                continue
            }
            if !pending.isEmpty {
                elements.append(deferred(pending))
                pending = []
            }
            switch node {
            case let .item(item):
                elements.append(action(for: item))
            case let .submenu(submenu):
                elements.append(menu(for: submenu))
            case .pending:
                break
            }
        }
        if !pending.isEmpty {
            elements.append(deferred(pending))
        }
        return elements
    }

    func action(for item: MenuPlanItem) -> UIAction {
        var attributes: UIMenuElement.Attributes = []
        if item.isDestructive {
            attributes.insert(.destructive)
        }
        if item.isDisabled {
            attributes.insert(.disabled)
        }
        let perform = perform
        return UIAction(
            title: item.title,
            subtitle: item.subtitle,
            image: UIImage(systemName: item.symbol),
            attributes: attributes,
            state: item.isSelected ? .on : .off,
        ) { _ in
            perform(item)
        }
    }

    func menu(for submenu: MenuPlanSubmenu) -> UIMenu {
        let children: [UIMenuElement] = if submenu.sections.count == 1, let only = submenu.sections.first {
            only.map(action(for:))
        } else {
            submenu.sections.map { section in
                UIMenu(options: .displayInline, children: section.map(action(for:)))
            }
        }
        return UIMenu(
            title: submenu.title,
            image: UIImage(systemName: submenu.symbol),
            children: children,
        )
    }

    /// One deferred element for these pending actions. Its provider
    /// completes exactly once, with nothing when they resolve to nothing.
    func deferred(_ actions: [MenuActionID]) -> UIMenuElement {
        let renderer = self
        return deferredFactory { completion in
            Task { @MainActor in
                let nodes = await renderer.resolvePending(actions)
                completion(renderer.elements(for: nodes))
            }
        }
    }

    // MARK: - Swipe and VoiceOver

    /// One trailing action: the short title, the same symbol. An action
    /// that asks first lets the row slide back while the alert shows.
    func swipeConfiguration(for item: MenuPlanItem?) -> UISwipeActionsConfiguration? {
        guard let item else {
            return nil
        }
        let perform = perform
        let action = UIContextualAction(
            style: item.isDestructive ? .destructive : .normal,
            title: item.shortTitle ?? item.title,
        ) { _, _, completion in
            perform(item)
            completion(!item.confirms)
        }
        action.image = UIImage(systemName: item.symbol)
        action.accessibilityLabel = item.title
        return UISwipeActionsConfiguration(actions: [action])
    }

    /// The menu as VoiceOver actions, in its order. A submenu gives one
    /// action per pick, named after both ("Add to Playlist: Mix"). An item
    /// waiting for an async fact (Go to Artist) loads it when chosen and
    /// runs what it turns into only when that is a single action, or a
    /// submenu whose first pick is the plain choice (the main artist).
    /// Any other submenu runs nothing: its picks were never offered.
    func accessibilityActions(for plan: MenuPlan) -> [UIAccessibilityCustomAction] {
        plan.sections.flatMap(\.self).flatMap { node -> [UIAccessibilityCustomAction] in
            switch node {
            case let .item(item):
                item.isDisabled ? [] : [accessibilityAction(for: item, named: item.title)]
            case let .submenu(submenu):
                submenu.sections.flatMap(\.self).filter { !$0.isDisabled }.map { item in
                    accessibilityAction(
                        for: item,
                        named: String(localized: "\(submenu.title): \(item.title)"),
                    )
                }
            case let .pending(id, title):
                [pendingAccessibilityAction(for: id, named: title)]
            }
        }
    }

    private func accessibilityAction(for item: MenuPlanItem, named name: String) -> UIAccessibilityCustomAction {
        let perform = perform
        return UIAccessibilityCustomAction(
            name: name,
            image: UIImage(systemName: item.symbol),
        ) { _ in
            perform(item)
            return true
        }
    }

    private func pendingAccessibilityAction(for id: MenuActionID, named name: String) -> UIAccessibilityCustomAction {
        let renderer = self
        return UIAccessibilityCustomAction(name: name) { _ in
            Task { @MainActor in
                let nodes = await renderer.resolvePending([id])
                if let item = Self.runnableAlone(nodes.first), !item.isDisabled {
                    renderer.perform(item)
                }
            }
            return true
        }
    }

    /// What a waiting VoiceOver action may run by itself: a single item,
    /// or the first pick of a submenu that marks it as the plain choice.
    /// Never a pick of a list of choices, such as a playlist to add to.
    static func runnableAlone(_ node: MenuPlanNode?) -> MenuPlanItem? {
        switch node {
        case let .item(item):
            item
        case let .submenu(submenu) where submenu.firstPickIsDefault:
            submenu.sections.flatMap(\.self).first
        case .submenu, .pending, nil:
            nil
        }
    }
}
