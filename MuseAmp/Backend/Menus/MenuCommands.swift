//
//  MenuCommands.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Combine
import UIKit

// The Mac menu bar and the iPad (and Duo) keyboard shortcut list, built
// from the catalogue: each command takes its title, symbol and key from the
// action's one declaration. Every command carries its action's raw value
// (`propertyList`) and goes up the responder chain to
// `performMenuCommand(_:)`, which `AppDelegate` answers through the
// window's `MenuCommandCenter`. Select All and Delete keep the system's
// edit selectors, so a text field still selects and deletes its own text;
// they plan the page's selection with the page's own host and perform its
// Select All and Delete, the items its selection "…" offers.
// The player's bare keys (Space, ⌘←, ⌘→) are separate key commands the
// root offers (`MenuCommandCenter.keyCommands()`): they give way to a text
// field, while the same commands in the Controls menu stay on.

/// The responder-chain entry point of every menu bar and keyboard command.
@objc
@MainActor
protocol MenuCommandResponder {
    func performMenuCommand(_ sender: UICommand)
}

/// A page with a Select mode, as the Edit menu reaches it: the host behind
/// its selection "…" (whose page handler selects every row) and what it
/// has selected. A page gains Select All and Delete by conforming.
@MainActor
protocol MenuSelectionCommandTarget: AnyObject {
    var menus: MenuHost { get }
    /// Nil outside Select mode.
    func currentSelection() -> MenuSelection?
}

/// What the window shows besides the facts.
nonisolated struct MenuCommandContext: Hashable, Sendable {
    /// A text field or an editable text view has focus.
    var isEditingText = false
    /// A sheet or an alert covers the window.
    var isCovered = false
    /// What covers the window is not the app's own: the Files picker, a
    /// share sheet, an alert. Their text fields cannot be seen from here,
    /// so the player's bare keys stay off under them.
    var isCoveredBySystem = false
}

/// What a command shows now.
nonisolated struct MenuCommandState: Hashable, Sendable {
    var title: String
    var symbol: String
    var isEnabled: Bool
}

/// What a command carries: its action, and for a submenu pick the submenu
/// and the pick (a playlist, an artist).
nonisolated struct MenuCommandPayload: Hashable, Sendable {
    var action: MenuActionID
    /// The submenu's action, for a pick inside one.
    var parent: MenuActionID?
    /// The pick's argument, as `choiceID(for:)` names it.
    var choice: String?
    /// A bare key the root offers (Space, ⌘←, ⌘→), not a menu item: it
    /// gives way to a text field.
    var isKey: Bool

    init(action: MenuActionID, parent: MenuActionID? = nil, choice: String? = nil, isKey: Bool = false) {
        self.action = action
        self.parent = parent
        self.choice = choice
        self.isKey = isKey
    }

    /// The action's raw value; a dictionary for a submenu pick, so the
    /// pick's New Playlist… differs from File's, and for a key.
    var propertyList: Any {
        guard parent != nil || choice != nil || isKey else {
            return action.rawValue
        }
        var list = ["action": action.rawValue]
        list["parent"] = parent?.rawValue
        list["choice"] = choice
        list["key"] = isKey ? "1" : nil
        return list
    }

    init?(propertyList: Any?) {
        if let raw = propertyList as? String, let action = MenuActionID(rawValue: raw) {
            self.init(action: action)
            return
        }
        guard let list = propertyList as? [String: String],
              let raw = list["action"], let action = MenuActionID(rawValue: raw)
        else {
            return nil
        }
        self.init(
            action: action,
            parent: list["parent"].flatMap(MenuActionID.init(rawValue:)),
            choice: list["choice"],
            isKey: list["key"] == "1",
        )
    }

    static func choiceID(for argument: MenuArgument) -> String? {
        switch argument {
        case .none: nil
        case let .playlist(id): "playlist:\(id.uuidString)"
        case let .artist(artist): "artist:\(artist.key)"
        case let .text(text): "text:\(text)"
        case let .number(number): "number:\(number)"
        case let .page(command): "page:\(command)"
        }
    }
}

@MainActor
enum MenuCommands {
    nonisolated enum Menu: CaseIterable, Hashable, Sendable {
        case file
        case song
        case controls
        case edit
    }

    /// What a command is about.
    nonisolated enum Target: Hashable, Sendable {
        /// Planned as on the page whose "…" offers it (File).
        case page(MenuPage, MenuPlace.Screen)
        /// The player (Controls).
        case player
        /// The playing song (Song).
        case playingSong
        /// The page on screen in Select mode (Edit).
        case selection
    }

    nonisolated struct Entry: Hashable, Sendable {
        var action: MenuActionID
        var target: Target
    }

    // MARK: - The menus, declared once

    static func sections(of menu: Menu) -> [[Entry]] {
        switch menu {
        case .file:
            [[
                Entry(action: .newPlaylist, target: .page(.playlists, .playlists)),
                Entry(action: .importSongs, target: .page(.songs(artistKey: nil), .songs(artistKey: nil))),
                Entry(action: .importPlaylist, target: .page(.playlists, .playlists)),
            ]]
        case .song:
            [[.like], [.addToPlaylist, .goToAlbum, .goToArtist]]
                .map { $0.map { Entry(action: $0, target: .playingSong) } }
        case .controls:
            [[.playPause, .nextTrack, .previousTrack], [.shuffleQueue]]
                .map { $0.map { Entry(action: $0, target: .player) } }
        case .edit:
            [[
                Entry(action: .selectAll, target: .selection),
                Entry(action: .deleteFromLibrary, target: .selection),
            ]]
        }
    }

    static var entries: [Entry] {
        Menu.allCases.flatMap { sections(of: $0).flatMap(\.self) }
    }

    static func entry(for action: MenuActionID) -> Entry? {
        entries.first { $0.action == action }
    }

    static func title(of menu: Menu) -> String {
        switch menu {
        case .file: String(localized: "File")
        case .song: String(localized: "Song")
        case .controls: String(localized: "Controls")
        case .edit: String(localized: "Edit")
        }
    }

    static func identifier(of menu: Menu) -> UIMenu.Identifier {
        switch menu {
        case .file: UIMenu.Identifier("museamp.menu.file")
        case .song: UIMenu.Identifier("museamp.menu.song")
        case .controls: UIMenu.Identifier("museamp.menu.controls")
        case .edit: UIMenu.Identifier("museamp.menu.edit")
        }
    }

    // MARK: - Requests and states

    /// The actions an entry may plan as. Edit's Delete is the selection's
    /// red item: Delete from Library for songs and albums, Delete
    /// Playlists for playlists (which leaves Liked Songs out).
    static func actions(of entry: Entry) -> [MenuActionID] {
        guard entry.target == .selection, entry.action == .deleteFromLibrary else {
            return [entry.action]
        }
        return [.deleteFromLibrary, .deletePlaylist]
    }

    /// The request a target's commands are planned with. The playing song
    /// is shown in Now Playing, so Go to Album and Go to Artist open from
    /// the player. Nil for Select mode (the page's host plans it) and for
    /// the Song menu with nothing playing.
    static func request(for target: Target, playingSong: SongRef?) -> MenuRequest? {
        switch target {
        case let .page(page, screen):
            MenuRequest(subject: .page(page), place: MenuPlace(screen), surface: .menuBar)
        case .player:
            MenuRequest(subject: .page(.nowPlaying), place: MenuPlace(.nowPlaying), surface: .menuBar)
        case .playingSong:
            // Like, Add to Playlist and Go to never ask which songs are
            // downloaded: skip the library query and the file check.
            playingSong.map {
                MenuRequest(
                    subject: .song($0),
                    place: MenuPlace(.nowPlaying),
                    surface: .menuBar,
                    leavesOut: [.downloaded, .repairable],
                )
            }
        case .selection:
            nil
        }
    }

    /// The command for `entry` as it should show: the planned item's
    /// title and symbol, off when the plan does not offer it. `isKey` is
    /// the bare key the root offers for it, which gives way to typing.
    static func state(
        of entry: Entry,
        node: MenuPlanNode?,
        facts: MenuFacts,
        context: MenuCommandContext,
        isKey: Bool = false,
    ) -> MenuCommandState {
        let action = MenuCatalogue.action(entry.action)
        let subject = MenuSubject.page(.nowPlaying)
        // Edit's Delete deletes whatever the page selected (songs, albums,
        // playlists), so it takes the swipe's short title.
        let isEdit = entry.target == .selection
        var state = MenuCommandState(
            title: isEdit ? action.shortTitle ?? action.title(facts, subject) : action.title(facts, subject),
            symbol: action.symbol(facts, subject),
            isEnabled: false,
        )
        switch node {
        case let .item(item)?:
            state.title = isEdit ? item.shortTitle ?? item.title : item.title
            state.symbol = item.symbol
            state.isEnabled = !item.isDisabled
        case let .submenu(submenu)?:
            state.title = submenu.title
            state.symbol = submenu.symbol
            state.isEnabled = true
        case let .pending(_, title)?:
            // Go to Artist before the credits are read.
            state.title = isEdit ? state.title : title
        case nil:
            break
        }
        // A focused text field takes ⌘A and ⌫ through the system's own
        // selectors, and Space and the arrows as typing; the menu's
        // Controls stay on, clicked.
        if context.isEditingText, entry.target == .selection || isKey {
            state.isEnabled = false
        }
        if isKey, context.isCoveredBySystem {
            state.isEnabled = false
        }
        if context.isCovered, !worksUnderSheet(entry) {
            state.isEnabled = false
        }
        return state
    }

    /// The player's commands whose key edits text (Space, ⌘←, ⌘→): the menu
    /// item carries no key, and the root offers the key on its own.
    static func hasSeparateKey(_ entry: Entry) -> Bool {
        entry.target != .selection && MenuCatalogue.action(entry.action).key?.editsText == true
    }

    /// Whether `controller`, shown over the window, is UIKit's or the
    /// system's rather than the app's: an alert, the Files picker, a share
    /// sheet. A navigation controller counts as the page it shows.
    static func isSystemController(_ controller: UIViewController) -> Bool {
        let shown = (controller as? UINavigationController)?.topViewController ?? controller
        return Bundle(for: type(of: shown)) != Bundle.main
    }

    /// The controller on top of everything `root` and its children
    /// present: Search presents in its own context, so its alerts are not
    /// the root's.
    static func topPresentedController(in root: UIViewController) -> UIViewController? {
        if var presented = root.presentedViewController {
            while let next = presented.presentedViewController {
                presented = next
            }
            return presented
        }
        for child in root.children {
            if let presented = topPresentedController(in: child) {
                return presented
            }
        }
        return nil
    }

    /// The player's controls and Like change nothing on screen, so they
    /// work while a sheet or an alert is up; the rest open something.
    static func worksUnderSheet(_ entry: Entry) -> Bool {
        entry.target == .player || entry.action == .like
    }

    /// The planned item a command performs: the item itself, or the pick
    /// inside its submenu.
    static func item(for payload: MenuCommandPayload, in node: MenuPlanNode?) -> MenuPlanItem? {
        switch node {
        case let .item(item)? where payload.parent == nil && plansAs(payload.action, item.action):
            item
        case let .submenu(submenu)? where payload.parent == submenu.action:
            submenu.sections.flatMap(\.self).first { item in
                item.action == payload.action
                    && MenuCommandPayload.choiceID(for: item.argument) == payload.choice
            }
        default:
            nil
        }
    }

    /// Whether the command `command` performs a planned `action`: itself,
    /// or for Edit's Delete the selection's red item.
    static func plansAs(_ command: MenuActionID, _ action: MenuActionID) -> Bool {
        guard command != action else {
            return true
        }
        return entry(for: command).map { actions(of: $0).contains(action) } ?? false
    }

    // MARK: - Commands

    static let performSelector = #selector(MenuCommandResponder.performMenuCommand(_:))
    static let selectAllSelector = #selector(UIResponderStandardEditActions.selectAll(_:))
    static let deleteSelector = #selector(UIResponderStandardEditActions.delete(_:))

    /// What a command calls: Edit's two keep the system's selectors, so a
    /// text field with focus selects and deletes its own text.
    static func selector(for entry: Entry) -> Selector {
        guard entry.target == .selection else {
            return performSelector
        }
        return entry.action == .selectAll ? selectAllSelector : deleteSelector
    }

    /// The Edit command a system edit selector stands for.
    static func editAction(for selector: Selector) -> MenuActionID? {
        switch selector {
        case selectAllSelector: .selectAll
        case deleteSelector: .deleteFromLibrary
        default: nil
        }
    }

    static func command(for entry: Entry, state: MenuCommandState) -> UICommand {
        let action = MenuCatalogue.action(entry.action)
        let payload = MenuCommandPayload(action: entry.action)
        let image = UIImage(systemName: state.symbol)
        guard let key = action.key, !hasSeparateKey(entry) else {
            return UICommand(
                title: state.title,
                image: image,
                action: selector(for: entry),
                propertyList: payload.propertyList,
            )
        }
        let command = UIKeyCommand(
            title: state.title,
            image: image,
            action: selector(for: entry),
            input: key.keyInput,
            modifierFlags: key.modifierFlags,
            propertyList: payload.propertyList,
        )
        // The ⌘ shortcut list on iPad shows it.
        command.discoverabilityTitle = state.title
        return command
    }

    /// The bare key of a player command (`hasSeparateKey`), offered by the
    /// root: off while a text field has focus or a system sheet is up, and
    /// it does not repeat while held.
    static func keyCommand(for entry: Entry, state: MenuCommandState) -> UIKeyCommand? {
        guard hasSeparateKey(entry), let key = MenuCatalogue.action(entry.action).key else {
            return nil
        }
        let command = UIKeyCommand(
            title: state.title,
            image: UIImage(systemName: state.symbol),
            action: performSelector,
            input: key.keyInput,
            modifierFlags: key.modifierFlags,
            propertyList: MenuCommandPayload(action: entry.action, isKey: true).propertyList,
        )
        command.discoverabilityTitle = state.title
        if key.input == .space {
            // Space would otherwise scroll a list or press the focused row.
            // A text field still types it: the command is off then.
            command.wantsPriorityOverSystemBehavior = true
        }
        if #available(iOS 17.0, macCatalyst 17.0, *) {
            command.repeatBehavior = .nonRepeatable
        }
        return command
    }

    /// A submenu's picks (Add to Playlist >, Go to Artist >): no keys, and
    /// each names its submenu, so New Playlist… there is not File's.
    static func menu(for submenu: MenuPlanSubmenu) -> UIMenu {
        UIMenu(
            title: submenu.title,
            image: UIImage(systemName: submenu.symbol),
            children: submenu.sections.map { section in
                UIMenu(options: .displayInline, children: section.map { item in
                    UICommand(
                        title: item.title,
                        image: UIImage(systemName: item.symbol),
                        action: performSelector,
                        propertyList: MenuCommandPayload(
                            action: item.action,
                            parent: submenu.action,
                            choice: MenuCommandPayload.choiceID(for: item.argument),
                        ).propertyList,
                        attributes: item.isDisabled ? .disabled : [],
                    )
                })
            },
        )
    }

    /// A menu's children: inline sections of commands, a submenu where the
    /// plan has one. `resolve` plans an entry now.
    static func children(
        of menu: Menu,
        resolve: (Entry) -> (node: MenuPlanNode?, state: MenuCommandState),
    ) -> [UIMenuElement] {
        sections(of: menu).map { section in
            UIMenu(options: .displayInline, children: section.map { entry -> UIMenuElement in
                let (node, state) = resolve(entry)
                if case let .submenu(submenu)? = node {
                    return Self.menu(for: submenu)
                }
                return command(for: entry, state: state)
            })
        }
    }

    // MARK: - Building

    /// Adds File's commands at its top, Song after Edit, Controls after
    /// View, and puts Select All and Delete in place of the system's own
    /// (same selectors). The other system menus stay as they are.
    static func build(
        _ builder: any UIMenuBuilder,
        resolve: (Entry) -> (node: MenuPlanNode?, state: MenuCommandState),
    ) {
        let file = UIMenu(
            options: .displayInline,
            children: children(of: .file, resolve: resolve),
        )
        let song = UIMenu(
            title: title(of: .song),
            identifier: identifier(of: .song),
            children: children(of: .song, resolve: resolve),
        )
        let controls = UIMenu(
            title: title(of: .controls),
            identifier: identifier(of: .controls),
            children: children(of: .controls, resolve: resolve),
        )
        let editCommands = sections(of: .edit).flatMap(\.self).map { entry in
            command(for: entry, state: resolve(entry).state)
        }

        // Import Songs… takes ⌘O, as Import does in Music on the Mac. The
        // app opens no documents, so the system's Open… (also ⌘O) goes;
        // two items on one key leave UIKit to pick either.
        if builder.menu(for: .open) != nil {
            builder.remove(menu: .open)
        }
        if builder.menu(for: .file) != nil {
            builder.insertChild(file, atStartOfMenu: .file)
        } else if builder.menu(for: .edit) != nil {
            builder.insertSibling(
                UIMenu(title: title(of: .file), identifier: identifier(of: .file), children: [file]),
                beforeMenu: .edit,
            )
        }

        if builder.menu(for: .edit) != nil {
            builder.insertSibling(song, afterMenu: .edit)
        } else if builder.menu(for: identifier(of: .file)) != nil {
            builder.insertSibling(song, afterMenu: identifier(of: .file))
        } else if builder.menu(for: .file) != nil {
            builder.insertSibling(song, afterMenu: .file)
        }
        if builder.menu(for: .view) != nil {
            builder.insertSibling(controls, afterMenu: .view)
        } else if builder.menu(for: song.identifier) != nil {
            builder.insertSibling(controls, afterMenu: song.identifier)
        }

        if builder.menu(for: .standardEdit) != nil {
            builder.replaceChildren(ofMenu: .standardEdit) { children in
                editChildren(children, replacingWith: editCommands)
            }
        } else if builder.menu(for: .edit) != nil {
            builder.insertChild(
                UIMenu(identifier: identifier(of: .edit), options: .displayInline, children: editCommands),
                atEndOfMenu: .edit,
            )
        }
    }

    /// The system's Edit section with Select All and Delete swapped for
    /// ours, in place; added at the end when the system has none.
    static func editChildren(
        _ children: [UIMenuElement],
        replacingWith commands: [UICommand],
    ) -> [UIMenuElement] {
        var remaining = commands
        var result = children.map { element -> UIMenuElement in
            guard let system = element as? UICommand,
                  let index = remaining.firstIndex(where: { $0.action == system.action })
            else {
                return element
            }
            return remaining.remove(at: index)
        }
        result.append(contentsOf: remaining as [UIMenuElement])
        return result
    }

    // MARK: - Focus

    /// Whether a text field or an editable text view has focus.
    static func isEditingText() -> Bool {
        let probe = FirstResponderProbe()
        UIApplication.shared.sendAction(#selector(UIResponder.reportFirstResponder(_:)), to: nil, from: probe, for: nil)
        return isTextEntry(probe.responder)
    }

    static func isTextEntry(_ responder: UIResponder?) -> Bool {
        switch responder {
        case let textView as UITextView:
            textView.isEditable
        case is UIKeyInput:
            true
        default:
            false
        }
    }
}

/// Finds the first responder: the action goes to it first.
@MainActor
final class FirstResponderProbe: NSObject {
    weak var responder: UIResponder?
}

extension UIResponder {
    @objc func reportFirstResponder(_ sender: Any?) {
        (sender as? FirstResponderProbe)?.responder = self
    }
}

extension MenuKey {
    var keyInput: String {
        switch input {
        case let .character(character): character
        case .space: " "
        case .leftArrow: UIKeyCommand.inputLeftArrow
        case .rightArrow: UIKeyCommand.inputRightArrow
        case .delete: UIKeyCommand.inputDelete
        }
    }

    var modifierFlags: UIKeyModifierFlags {
        command ? .command : []
    }
}

// MARK: - The window's commands

/// Plans, checks and performs the window's commands. `AppDelegate` asks it
/// from the responder chain; the root owns it. Everything a command does
/// goes through the menu host, as a pick in a menu would.
///
/// The Mac checks every command each time a menu opens and every key press
/// that matches one, so a plan is kept for the rest of the run-loop turn,
/// and dropped sooner when the player, the playlists or the credits change.
@MainActor
final class MenuCommandCenter {
    let host: MenuHost
    private let readContext: @MainActor () -> MenuCommandContext
    /// The page on screen when it has a Select mode and nothing covers it.
    private let readSelectionPage: @MainActor () -> MenuSelectionCommandTarget?
    /// Builds the menu bar again: the playing song, its artists or the
    /// playlists changed.
    var onNeedsRebuild: @MainActor () -> Void = {
        UIMenuSystem.main.setNeedsRebuild()
    }

    /// The playing song's artists for Go to Artist, read once per song.
    private var credits: (trackID: String, artists: [ArtistReference])?
    private var creditsTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private nonisolated(unsafe) var playlistsObserver: NSObjectProtocol?

    // This turn's plans.
    private var plannedFacts: [MenuCommands.Target: Planned] = [:]
    private var plannedNodes: [MenuCommands.Entry: MenuPlanNode?] = [:]
    private var plannedPicks: [MenuCommands.Entry: [MenuCommandPayload: MenuPlanItem]] = [:]
    private var dropsPlansAfterTurn = false

    /// The last bare key performed, for systems that repeat a held key.
    private var lastKey: (action: MenuActionID, time: TimeInterval)?
    /// A held key's repeats arrive closer together than this.
    static let keyRepeatWindow: TimeInterval = 0.6

    /// A target's request and facts, and the host that plans and performs
    /// them: the window's, or for Edit the page's own.
    private struct Planned {
        var request: MenuRequest
        var facts: MenuFacts
        var host: MenuHost
    }

    init(
        host: MenuHost,
        context: @escaping @MainActor () -> MenuCommandContext,
        selectionPage: @escaping @MainActor () -> MenuSelectionCommandTarget? = { nil },
    ) {
        self.host = host
        readContext = context
        readSelectionPage = selectionPage
    }

    deinit {
        if let playlistsObserver {
            NotificationCenter.default.removeObserver(playlistsObserver)
        }
    }

    /// Follows the player and the playlists, so the menus show what is
    /// playing and list the right playlists.
    func start() {
        guard cancellables.isEmpty else {
            return
        }
        host.playbackController.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.dropPlans()
            }
            .store(in: &cancellables)
        host.playbackController.$snapshot
            .map { $0.currentTrack?.id }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.playingSongDidChange()
            }
            .store(in: &cancellables)
        playlistsObserver = NotificationCenter.default.addObserver(
            forName: .playlistsDidChange,
            object: host.environment.playlistStore,
            queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dropPlans()
                self?.onNeedsRebuild()
            }
        }
    }

    // MARK: Planning

    /// Forgets this turn's plans: the next check plans again.
    func dropPlans() {
        plannedFacts = [:]
        plannedNodes = [:]
        plannedPicks = [:]
    }

    private func dropPlansAfterThisTurn() {
        guard !dropsPlansAfterTurn else {
            return
        }
        dropsPlansAfterTurn = true
        DispatchQueue.main.async { [weak self] in
            self?.dropsPlansAfterTurn = false
            self?.dropPlans()
        }
    }

    var playingSong: SongRef? {
        requestAndFacts(for: .player)?.facts.player.song
    }

    /// A target's request and facts, read once per turn.
    private func requestAndFacts(for target: MenuCommands.Target) -> Planned? {
        if let planned = plannedFacts[target] {
            return planned
        }
        guard let planned = makePlanned(for: target) else {
            return nil
        }
        plannedFacts[target] = planned
        dropPlansAfterThisTurn()
        return planned
    }

    private func makePlanned(for target: MenuCommands.Target) -> Planned? {
        if target == .selection {
            // The page's selection, planned by the page's host as its
            // selection "…" is: its place, its row count, its confirmations.
            guard let page = readSelectionPage(), let selection = page.currentSelection() else {
                return nil
            }
            let request = page.menus.makeRequest(.selection(selection), surface: .menuBar)
            return Planned(request: request, facts: page.menus.factsSource.quickFacts(for: request), host: page.menus)
        }
        let song = target == .playingSong ? playingSong : nil
        guard let request = MenuCommands.request(for: target, playingSong: song) else {
            return nil
        }
        var facts = host.factsSource.quickFacts(for: request)
        if case let .song(song) = request.subject, let credits, credits.trackID == song.trackID {
            facts.credits[song.trackID] = credits.artists
            facts.loaded.insert(.credits)
        }
        return Planned(request: request, facts: facts, host: host)
    }

    /// The entry planned now: its request, facts, node and host.
    func plan(_ entry: MenuCommands.Entry) -> (request: MenuRequest, facts: MenuFacts, node: MenuPlanNode?, host: MenuHost)? {
        guard let planned = requestAndFacts(for: entry.target) else {
            return nil
        }
        if let node = plannedNodes[entry] {
            return (planned.request, planned.facts, node, planned.host)
        }
        let node = MenuCommands.actions(of: entry).lazy
            .compactMap { MenuPlanner.node(for: $0, request: planned.request, facts: planned.facts) }
            .first
        plannedNodes[entry] = node
        return (planned.request, planned.facts, node, planned.host)
    }

    func resolve(
        _ entry: MenuCommands.Entry,
        context: MenuCommandContext? = nil,
        isKey: Bool = false,
    ) -> (node: MenuPlanNode?, state: MenuCommandState) {
        let context = context ?? readContext()
        let planned = plan(entry)
        let facts = planned?.facts ?? MenuFacts()
        let state = MenuCommands.state(of: entry, node: planned?.node, facts: facts, context: context, isKey: isKey)
        return (planned?.node, state)
    }

    /// The planned item a payload performs; a submenu's picks are looked up
    /// by payload, not searched for each pick.
    private func item(for payload: MenuCommandPayload, entry: MenuCommands.Entry, node: MenuPlanNode?) -> MenuPlanItem? {
        guard payload.parent != nil, case let .submenu(submenu)? = node else {
            return MenuCommands.item(for: payload, in: node)
        }
        if let picks = plannedPicks[entry] {
            return picks[MenuCommandPayload(action: payload.action, parent: payload.parent, choice: payload.choice)]
        }
        var picks: [MenuCommandPayload: MenuPlanItem] = [:]
        for item in submenu.sections.flatMap(\.self) {
            let key = MenuCommandPayload(
                action: item.action,
                parent: submenu.action,
                choice: MenuCommandPayload.choiceID(for: item.argument),
            )
            picks[key] = picks[key] ?? item
        }
        plannedPicks[entry] = picks
        return picks[MenuCommandPayload(action: payload.action, parent: payload.parent, choice: payload.choice)]
    }

    /// The state of the command carrying `payload`; nil when it is not
    /// one of the menu bar's.
    func state(for payload: MenuCommandPayload) -> MenuCommandState? {
        guard let entry = MenuCommands.entry(for: payload.parent ?? payload.action) else {
            return nil
        }
        let (node, state) = resolve(entry, isKey: payload.isKey)
        guard payload.parent != nil else {
            return state
        }
        // A pick inside Add to Playlist > or Go to Artist >.
        guard state.isEnabled, let item = item(for: payload, entry: entry, node: node) else {
            return MenuCommandState(title: state.title, symbol: state.symbol, isEnabled: false)
        }
        return MenuCommandState(title: item.title, symbol: item.symbol, isEnabled: !item.isDisabled)
    }

    // MARK: Responder chain

    /// Whether a responder can take `action` now; nil when it is not a
    /// menu bar command. Off means the key goes on to whatever has focus,
    /// so Space types in a text field.
    func canPerform(_ action: Selector, sender: Any?) -> Bool? {
        if let command = sender as? UICommand, command.action == action,
           let payload = MenuCommandPayload(propertyList: command.propertyList)
        {
            return state(for: payload)?.isEnabled
        }
        if action == MenuCommands.performSelector {
            // The Mac menu bar asks with its own item, which has no payload;
            // `validate(_:)` then turns the command on or off.
            return sender != nil && !(sender is UICommand)
        }
        guard let edit = MenuCommands.editAction(for: action) else {
            return nil
        }
        return state(for: MenuCommandPayload(action: edit))?.isEnabled
    }

    /// Titles a command as it shows now: Play or Pause, Like or Unlike.
    func validate(_ command: UICommand) {
        guard let payload = MenuCommandPayload(propertyList: command.propertyList),
              let state = state(for: payload)
        else {
            return
        }
        command.title = state.title
        command.image = UIImage(systemName: state.symbol)
        if let keyCommand = command as? UIKeyCommand {
            keyCommand.discoverabilityTitle = state.title
        }
        if state.isEnabled {
            command.attributes.remove(.disabled)
        } else {
            command.attributes.insert(.disabled)
        }
    }

    /// Carries out a command through the host, as a pick from a menu: Edit's
    /// two through the page's host, as its selection "…" does. Nothing
    /// happens when it is off now, or for a held key's repeats.
    func perform(_ payload: MenuCommandPayload) {
        guard let entry = MenuCommands.entry(for: payload.parent ?? payload.action),
              state(for: payload)?.isEnabled == true
        else {
            AppLog.info(self, "perform \(payload.action.rawValue) skipped: not offered now")
            return
        }
        guard !isKeyRepeat(payload) else {
            return
        }
        guard let planned = plan(entry),
              let item = item(for: payload, entry: entry, node: planned.node)
        else {
            return
        }
        if planned.host === host {
            host.place = planned.request.place
        }
        planned.host.perform(item, request: planned.request, facts: planned.facts)
        // Select All changed the selection this turn.
        dropPlans()
    }

    func perform(_ command: UICommand) {
        guard let payload = MenuCommandPayload(propertyList: command.propertyList) else {
            return
        }
        perform(payload)
    }

    /// Select All or Delete from the system's edit selectors.
    func performEdit(_ action: Selector) {
        guard let edit = MenuCommands.editAction(for: action) else {
            return
        }
        perform(MenuCommandPayload(action: edit))
    }

    /// From iOS 17 a key command marked non-repeating is not sent again
    /// while held (`systemDropsRepeats`). Before that, the same bare key
    /// again within `keyRepeatWindow` of the last is taken as held, and the
    /// window moves on with each repeat.
    func isKeyRepeat(
        _ payload: MenuCommandPayload,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        systemDropsRepeats: Bool = MenuCommandCenter.systemDropsKeyRepeats,
    ) -> Bool {
        guard payload.isKey, !systemDropsRepeats else {
            return false
        }
        defer { lastKey = (payload.action, now) }
        guard let lastKey, lastKey.action == payload.action else {
            return false
        }
        return now - lastKey.time < Self.keyRepeatWindow
    }

    static var systemDropsKeyRepeats: Bool {
        if #available(iOS 17.0, macCatalyst 17.0, *) {
            return true
        }
        return false
    }

    // MARK: Building

    func build(_ builder: any UIMenuBuilder) {
        let context = readContext()
        MenuCommands.build(builder) { resolve($0, context: context) }
    }

    /// The player's bare keys, for the root's `keyCommands`: Space, ⌘→
    /// and ⌘←, titled as they are now for the iPad shortcut list.
    func keyCommands() -> [UIKeyCommand] {
        let context = readContext()
        return MenuCommands.entries.compactMap { entry in
            guard MenuCommands.hasSeparateKey(entry) else {
                return nil
            }
            return MenuCommands.keyCommand(for: entry, state: resolve(entry, context: context, isKey: true).state)
        }
    }

    private func playingSongDidChange() {
        creditsTask?.cancel()
        credits = nil
        dropPlans()
        onNeedsRebuild()
        guard let song = playingSong,
              let request = MenuCommands.request(for: .playingSong, playingSong: song)
        else {
            return
        }
        creditsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let loaded = await host.factsSource.facts([.credits], for: request)
            guard !Task.isCancelled, playingSong?.trackID == song.trackID else { return }
            credits = (song.trackID, loaded.credits[song.trackID] ?? [])
            dropPlans()
            onNeedsRebuild()
        }
    }
}
