//
//  MenuPlanner.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

/// One item of a planned menu.
nonisolated struct MenuPlanItem: Hashable, Sendable {
    var action: MenuActionID
    var title: String
    /// The swipe label.
    var shortTitle: String?
    var subtitle: String?
    var symbol: String
    var isDestructive: Bool
    var isDisabled: Bool
    /// The action asks before it runs.
    var confirms: Bool
    var argument: MenuArgument
    /// Ticked: the current sort, the current number of downloads.
    var isSelected = false
}

/// A submenu: one level only.
nonisolated struct MenuPlanSubmenu: Hashable, Sendable {
    var action: MenuActionID
    var title: String
    var symbol: String
    var sections: [[MenuPlanItem]]
    /// The first pick is the plain choice, so it may run without the
    /// others being shown: Go to Artist opens the main artist. Only
    /// actions that collapse a single choice set it; a VoiceOver action
    /// that waited for its facts runs nothing else.
    var firstPickIsDefault = false
}

nonisolated enum MenuPlanNode: Hashable, Sendable {
    case item(MenuPlanItem)
    case submenu(MenuPlanSubmenu)
    /// Waits for an async fact; the renderer makes it a deferred element.
    case pending(MenuActionID, title: String)
}

/// A menu as values: what the tests read and what the renderer draws.
nonisolated struct MenuPlan: Hashable, Sendable {
    var header: String?
    var sections: [[MenuPlanNode]]

    /// Every item at the top level, in order.
    var items: [MenuPlanItem] {
        sections.flatMap(\.self).compactMap { node in
            guard case let .item(item) = node else {
                return nil
            }
            return item
        }
    }

    var isEmpty: Bool {
        sections.isEmpty
    }

    /// A one-line picture of the menu:
    /// `«Header» [Play|Like] [Add to Playlist >] [Delete from Library!⚠]`.
    /// `!` red, `⚠` asks first, `⊘` disabled, `{…}` subtitle, `>` submenu,
    /// `⏳` waits for an async fact.
    var outline: String {
        outline(expandingSubmenus: false)
    }

    /// With submenus written out: `Add to Playlist >{[Mix|Road Trip] [New Playlist…]}`.
    func outline(expandingSubmenus: Bool) -> String {
        var parts: [String] = []
        if let header {
            parts.append("«\(header)»")
        }
        for section in sections {
            let nodes = section.map { node -> String in
                switch node {
                case let .item(item):
                    return Self.outline(item)
                case let .submenu(submenu):
                    guard expandingSubmenus else {
                        return "\(submenu.title) >"
                    }
                    let inner = submenu.sections
                        .map { "[" + $0.map(Self.outline).joined(separator: "|") + "]" }
                        .joined(separator: " ")
                    return "\(submenu.title) >{\(inner)}"
                case let .pending(_, title):
                    return "\(title) ⏳"
                }
            }
            parts.append("[" + nodes.joined(separator: "|") + "]")
        }
        return parts.joined(separator: " ")
    }

    private static func outline(_ item: MenuPlanItem) -> String {
        var text = item.title
        if let subtitle = item.subtitle {
            text += " {\(subtitle)}"
        }
        if item.isDestructive {
            text += "!"
        }
        if item.confirms {
            text += "⚠"
        }
        if item.isDisabled {
            text += "⊘"
        }
        if item.isSelected {
            text += "✓"
        }
        return text
    }
}

/// Turns a subject, a place, a surface and facts into a plan. Pure: no
/// UIKit, no stores; the facts are all it reads.
enum MenuPlanner {
    static func plan(_ request: MenuRequest, facts: MenuFacts) -> MenuPlan {
        var sections = MenuLayout.sections(for: request)
            .map { ids in ids.compactMap { node(for: $0, request: request, facts: facts) } }
            .filter { !$0.isEmpty }
        if sections.isEmpty, request.subject.selection != nil {
            // Selected rows nothing applies to (Liked Songs alone, empty)
            // offer what an empty selection does, not an empty menu.
            sections = MenuLayout.emptySelection
                .map { ids in ids.compactMap { node(for: $0, request: request, facts: facts) } }
                .filter { !$0.isEmpty }
        }
        return MenuPlan(header: header(for: request, facts: facts), sections: sections)
    }

    /// The nodes of these actions only: what a pending item resolves to
    /// once its facts are loaded.
    static func nodes(
        for actions: [MenuActionID],
        request: MenuRequest,
        facts: MenuFacts,
    ) -> [MenuPlanNode] {
        actions.compactMap { node(for: $0, request: request, facts: facts) }
    }

    /// The subject's swipe: its first red item, or the one its layout
    /// names, with the short title.
    static func swipeItem(_ request: MenuRequest, facts: MenuFacts) -> MenuPlanItem? {
        var request = request
        request.surface = .swipe
        let wanted = MenuLayout.swipeAction(for: request.subject)
        return plan(request, facts: facts).items.first { item in
            item.isDestructive && !item.isDisabled && (wanted == nil || item.action == wanted)
        }
    }

    /// Every long-press menu names its subject, a song as its row shows
    /// it (clean titles on or off).
    static func header(for request: MenuRequest, facts: MenuFacts) -> String? {
        guard request.surface == .contextMenu || request.surface == .pageButton else {
            return nil
        }
        switch request.subject {
        case let .song(song), let .queueItem(_, song):
            return song.title.sanitizedTrackTitle
        case let .lyricLine(line):
            return line.song.title.sanitizedTrackTitle
        case .download:
            return facts.songs(of: request.subject).first?.title.sanitizedTrackTitle
        case let .album(album):
            return album.title
        case let .artist(artist):
            return artist.menuName
        case let .playlist(id):
            return facts.playlist(id)?.name
        case let .selection(selection):
            return selection.isEmpty ? nil : selectionHeader(selection)
        case .page, .searchHistory:
            return nil
        }
    }

    /// "3 Songs", "2 Albums": what the selection's menu acts on.
    static func selectionHeader(_ selection: MenuSelection) -> String {
        let count = selection.count
        guard count != 1 else {
            return switch selection {
            case .songs: String(localized: "1 Song")
            case .albums: String(localized: "1 Album")
            case .artists: String(localized: "1 Artist")
            case .playlists: String(localized: "1 Playlist")
            }
        }
        return switch selection {
        case .songs: String(localized: "\(count) Songs")
        case .albums: String(localized: "\(count) Albums")
        case .artists: String(localized: "\(count) Artists")
        case .playlists: String(localized: "\(count) Playlists")
        }
    }

    static func node(for id: MenuActionID, request: MenuRequest, facts: MenuFacts) -> MenuPlanNode? {
        let action = MenuCatalogue.action(id)
        let subject = request.subject
        guard action.needs(for: subject).isSubset(of: facts.loaded) else {
            return .pending(id, title: action.title(facts, subject))
        }

        let isDisabled: Bool
        var subtitle = action.subtitle?(facts, subject)
        switch action.availability(facts, request) {
        case .hidden:
            return nil
        case .shown:
            isDisabled = false
        case let .disabled(reason):
            isDisabled = true
            subtitle = reason ?? subtitle
        }

        let item = MenuPlanItem(
            action: id,
            title: action.title(facts, subject),
            shortTitle: action.shortTitle,
            subtitle: subtitle,
            symbol: action.symbol(facts, subject),
            isDestructive: action.isDestructive,
            isDisabled: isDisabled,
            confirms: action.confirmation != nil,
            argument: .none,
        )
        guard let choices = action.choices else {
            return .item(item)
        }

        let sections = choices(facts, request)
            .map { $0.map { choice in choiceItem(for: choice, in: item) } }
            .filter { !$0.isEmpty }
        let picks = sections.flatMap(\.self)
        if picks.isEmpty {
            return nil
        }
        if action.collapsesSingleChoice, picks.count == 1, var only = picks.first {
            // One artist: a plain "Go to Artist" that opens it.
            only.title = item.title
            only.symbol = item.symbol
            only.subtitle = nil
            return .item(only)
        }
        return .submenu(MenuPlanSubmenu(
            action: id,
            title: item.title,
            symbol: item.symbol,
            sections: sections,
            firstPickIsDefault: action.collapsesSingleChoice,
        ))
    }

    private static func choiceItem(for choice: MenuChoice, in parent: MenuPlanItem) -> MenuPlanItem {
        let actionID = choice.action ?? parent.action
        let action = MenuCatalogue.action(actionID)
        return MenuPlanItem(
            action: actionID,
            title: choice.title,
            shortTitle: nil,
            subtitle: choice.subtitle,
            symbol: choice.symbol,
            isDestructive: action.isDestructive,
            isDisabled: parent.isDisabled || choice.isDisabled,
            confirms: action.confirmation != nil,
            argument: choice.argument,
            isSelected: choice.isSelected,
        )
    }
}
