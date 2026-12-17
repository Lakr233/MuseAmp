import Foundation
@testable import MuseAmp
import Testing
import UIKit

/// The renderer draws a plan and decides nothing.
@Suite(.serialized)
@MainActor
struct MenuRendererTests {
    private static func item(
        _ action: MenuActionID,
        _ title: String,
        red: Bool = false,
        disabled: Bool = false,
        confirms: Bool = false,
        shortTitle: String? = nil,
    ) -> MenuPlanItem {
        MenuPlanItem(
            action: action,
            title: title,
            shortTitle: shortTitle,
            subtitle: nil,
            symbol: "music.note",
            isDestructive: red,
            isDisabled: disabled,
            confirms: confirms,
            argument: .none,
        )
    }

    @Test
    func `a plan becomes a titled menu of inline sections`() throws {
        let plan = MenuPlan(header: "Hello", sections: [
            [.item(Self.item(.play, "Play")), .item(Self.item(.download, "Download", disabled: true))],
            [.item(Self.item(.deleteFromLibrary, "Delete from Library", red: true, confirms: true))],
        ])
        let menu = MenuRenderer(perform: { _ in }).menu(for: plan)

        #expect(menu.title == "Hello")
        let sections = menu.children.compactMap { $0 as? UIMenu }
        #expect(sections.count == 2)
        #expect(sections.allSatisfy { $0.options.contains(.displayInline) })
        let first = sections[0].children.compactMap { $0 as? UIAction }
        #expect(first.map(\.title) == ["Play", "Download"])
        #expect(first[1].attributes.contains(.disabled))
        let delete = try #require(sections[1].children.first as? UIAction)
        #expect(delete.attributes.contains(.destructive))
        #expect(delete.image != nil)
    }

    @Test
    func `neighbouring pending items share one deferred element that completes once`() async throws {
        let recorder = DeferredRecorder()
        let renderer = MenuRenderer(
            deferredFactory: { provider in
                recorder.providers.append(provider)
                return UIMenu(title: "placeholder", children: [])
            },
            perform: { _ in },
            resolvePending: { actions in
                recorder.resolved.append(actions)
                return [.item(Self.item(.goToArtist, "Go to Artist"))]
            },
        )
        let elements = renderer.elements(for: [
            .item(Self.item(.addToPlaylist, "Add to Playlist")),
            .pending(.goToArtist, title: "Go to Artist"),
            .pending(.goToAlbum, title: "Go to Album"),
            .item(Self.item(.copy, "Copy")),
        ])

        #expect(elements.count == 3)
        #expect(recorder.providers.count == 1)
        let provider = try #require(recorder.providers.first)
        provider { elements in
            recorder.completions += 1
            recorder.titles = elements.compactMap { ($0 as? UIAction)?.title }
        }
        await waitUntil("the deferred element completed") { recorder.completions > 0 }
        #expect(recorder.completions == 1)
        #expect(recorder.resolved == [[.goToArtist, .goToAlbum]])
        #expect(recorder.titles == ["Go to Artist"])
    }

    @Test
    func `a pending item that resolves to nothing still completes`() async throws {
        let recorder = DeferredRecorder()
        let renderer = MenuRenderer(
            deferredFactory: { provider in
                recorder.providers.append(provider)
                return UIMenu(children: [])
            },
            perform: { _ in },
        )
        _ = renderer.elements(for: [.pending(.goToArtist, title: "Go to Artist")])
        let provider = try #require(recorder.providers.first)
        provider { elements in
            recorder.completions += 1
            recorder.titles = elements.map(\.title)
        }
        await waitUntil("the deferred element completed") { recorder.completions > 0 }
        #expect(recorder.completions == 1)
        #expect(recorder.titles.isEmpty)
    }

    @Test
    func `the app's deferred element is uncached`() {
        let element = MenuRenderer.uncached { completion in completion([]) }
        #expect(element is UIDeferredMenuElement)
    }

    @Test
    func `a swipe that asks first lets the row slide back`() throws {
        let recorder = DeferredRecorder()
        let renderer = MenuRenderer(perform: { recorder.performed.append($0.action) })
        let asking = try #require(renderer.swipeConfiguration(for: Self.item(
            .deleteFromLibrary,
            "Delete from Library",
            red: true,
            confirms: true,
            shortTitle: "Delete",
        )))
        let action = try #require(asking.actions.first)
        #expect(asking.actions.count == 1)
        #expect(action.title == "Delete")
        #expect(action.accessibilityLabel == "Delete from Library")
        #expect(action.style == .destructive)
        #expect(action.image != nil)
        action.handler(action, UIView()) { recorder.swipeResults.append($0) }

        let direct = try #require(renderer.swipeConfiguration(for: Self.item(
            .removeFromQueue,
            "Remove from Queue",
            red: true,
            shortTitle: "Remove",
        )))
        let remove = try #require(direct.actions.first)
        remove.handler(remove, UIView()) { recorder.swipeResults.append($0) }

        #expect(recorder.performed == [.deleteFromLibrary, .removeFromQueue])
        #expect(recorder.swipeResults == [false, true])
        #expect(renderer.swipeConfiguration(for: nil) == nil)
    }

    @Test
    func `VoiceOver gets the enabled top-level items`() {
        let recorder = DeferredRecorder()
        let renderer = MenuRenderer(perform: { recorder.performed.append($0.action) })
        let plan = MenuPlan(header: "Hello", sections: [
            [.item(Self.item(.play, "Play")), .item(Self.item(.download, "Download", disabled: true))],
            [.submenu(MenuPlanSubmenu(action: .copy, title: "Copy", symbol: "doc.on.doc", sections: []))],
            [.item(Self.item(.deleteFromLibrary, "Delete from Library", red: true, confirms: true))],
        ])
        let actions = renderer.accessibilityActions(for: plan)

        #expect(actions.map(\.name) == ["Play", "Delete from Library"])
        _ = actions.first?.actionHandler?(actions[0])
        #expect(recorder.performed == [.play])
    }
}

@MainActor
private final class DeferredRecorder {
    var providers: [MenuRenderer.DeferredProvider] = []
    var resolved: [[MenuActionID]] = []
    var completions = 0
    var titles: [String] = []
    var performed: [MenuActionID] = []
    var swipeResults: [Bool] = []
}
