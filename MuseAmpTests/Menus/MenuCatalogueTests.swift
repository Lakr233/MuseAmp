import Foundation
@testable import MuseAmp
import Testing
import UIKit

/// Rules every declared action and every layout keeps.
@Suite(.serialized)
@MainActor
struct MenuCatalogueTests {
    @Test
    func `every action is declared exactly once`() {
        let ids = MenuCatalogue.all.map(\.id)
        #expect(ids.count == Set(ids).count)
        #expect(Set(ids) == Set(MenuActionID.allCases))
        for id in MenuActionID.allCases {
            #expect(MenuCatalogue.action(id).id == id)
        }
    }

    @Test
    func `every action has a symbol the system draws`() {
        let subjects: [MenuSubject] = [
            .song(MenuFixtures.hello),
            .download(trackID: "t1"),
            .album(MenuFixtures.album25),
            .playlist(MenuFixtures.mixID),
        ]
        let facts = [
            MenuFixtures.facts(),
            MenuFixtures.facts(liked: true, download: .failed),
            MenuFixtures.listFacts(serverTracks: [MenuFixtures.hello]),
        ]
        for action in MenuCatalogue.all {
            for subject in subjects {
                for facts in facts {
                    let symbol = action.symbol(facts, subject)
                    #expect(!symbol.isEmpty, "\(action.id.rawValue) has no symbol")
                    #expect(UIImage(systemName: symbol) != nil, "\(action.id.rawValue): \(symbol)")
                }
            }
        }
    }

    /// The titles are the catalogue's keys, so this runs in English.
    @Test(.enabled(if: Bundle.main.preferredLocalizations.first == "en"))
    func `every title is translated`() throws {
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let chinese = try #require(Bundle(path: path))
        let missing = "\u{1}missing"
        var titles = Set<String>()
        let allDownloaded = MenuFixtures.listFacts(serverTracks: [MenuFixtures.hello])
        for action in MenuCatalogue.all {
            titles.insert(action.title(allDownloaded, .album(MenuFixtures.album25)))
            titles.insert(action.title(MenuFixtures.facts(), .song(MenuFixtures.hello)))
            titles.insert(action.title(MenuFixtures.facts(liked: true), .song(MenuFixtures.hello)))
            if let shortTitle = action.shortTitle {
                titles.insert(shortTitle)
            }
        }
        for title in titles {
            let translated = chinese.localizedString(forKey: title, value: missing, table: nil)
            #expect(translated != missing && translated != title, "\(title) has no Chinese title")
        }
    }

    @Test
    func `a red action asks first unless it is one of the three that never do`() {
        // One recent search is typed again in a moment; Clear asks (§6.3).
        #expect(MenuCatalogue.unconfirmedDestructiveActions == [.removeFromQueue, .cancelDownload, .removeSearch])
        #expect(MenuCatalogue.confirmedPlainActions == [.removeDuplicates, .clearSearches])
        for action in MenuCatalogue.all {
            let exempt = MenuCatalogue.unconfirmedDestructiveActions.contains(action.id)
            if action.isDestructive {
                #expect((action.confirmation == nil) == exempt, "\(action.id.rawValue)")
            } else {
                let asks = MenuCatalogue.confirmedPlainActions.contains(action.id)
                #expect((action.confirmation != nil) == asks, "\(action.id.rawValue) asks but is not red")
                #expect(!exempt)
            }
        }
    }

    @Test
    func `a red action has a short swipe title`() {
        for action in MenuCatalogue.all where action.isDestructive {
            #expect(action.shortTitle?.isEmpty == false, "\(action.id.rawValue)")
        }
    }

    @Test
    func `confirmations are titled and confirmed with the action's name and name the song`() {
        let subject = MenuSubject.song(MenuFixtures.hello)
        let facts = MenuFixtures.facts()

        let delete = MenuCatalogue.action(.deleteFromLibrary)
        let deleteAlert = delete.confirmation?(facts, subject)
        #expect(deleteAlert?.title == delete.title(facts, subject))
        #expect(deleteAlert?.message == "Delete \"Hello\" from your library? This cannot be undone.")
        #expect(deleteAlert?.confirmTitle == delete.title(facts, subject))

        let remove = MenuCatalogue.action(.removeFromPlaylist)
        let removeAlert = remove.confirmation?(facts, subject)
        #expect(removeAlert?.title == remove.title(facts, subject))
        #expect(removeAlert?.message == "Remove \"Hello\" from this playlist?")
        #expect(removeAlert?.confirmTitle == remove.title(facts, subject))
    }

    @Test
    func `red actions come last in every layout, alone in their section`() throws {
        for layout in MenuLayout.all {
            let last = try #require(layout.sections.last, "\(layout.name) is empty")
            for section in layout.sections.dropLast() {
                for id in section {
                    #expect(!MenuCatalogue.action(id).isDestructive, "\(layout.name): \(id.rawValue) is red but not last")
                }
            }
            // The playing song and an artist have no red action;
            // elsewhere the last section is the red one.
            let red = last.filter { MenuCatalogue.action($0).isDestructive }
            #expect(red.isEmpty || red == last, "\(layout.name) mixes red and plain actions")
            #expect(red.isEmpty == MenuLayout.withoutRedActions.contains(layout.name), "\(layout.name)")
        }
    }

    @Test
    func `every layout follows the group order and names an action once`() {
        for layout in MenuLayout.all {
            var sections = layout.sections
            if layout.name == "searchLyricLine" {
                // A lyric result leads with its own two items, then the
                // song's menu.
                #expect(sections.first == [.playFromHere, .copyLine])
                sections.removeFirst()
                #expect(sections == MenuLayout.song)
            }
            let ids = layout.sections.flatMap(\.self)
            #expect(ids.count == Set(ids).count, "\(layout.name) names an action twice")
            let groups = sections.flatMap(\.self).map { MenuCatalogue.action($0).group }
            #expect(groups == groups.sorted(), "\(layout.name) is out of group order")
        }
    }

    @Test
    func `submenus go one level deep`() {
        let request = MenuFixtures.request(.song(MenuFixtures.hello), at: .songs(artistKey: nil))
        let facts = MenuFixtures.facts(credits: [MenuFixtures.adele, MenuFixtures.ed])
        for action in MenuCatalogue.all {
            guard let choices = action.choices else {
                continue
            }
            for choice in choices(facts, request).flatMap(\.self) {
                guard let picked = choice.action else {
                    continue
                }
                #expect(MenuCatalogue.action(picked).choices == nil, "\(action.id.rawValue) > \(picked.rawValue)")
            }
        }
    }

    @Test
    func `the plan's submenus hold items only`() {
        let plan = MenuFixtures.plan(
            .song(MenuFixtures.hello),
            at: .songs(artistKey: nil),
            facts: MenuFixtures.facts(credits: [MenuFixtures.adele, MenuFixtures.ed]),
        )
        let submenus = plan.sections.flatMap(\.self).compactMap { node -> MenuPlanSubmenu? in
            guard case let .submenu(submenu) = node else {
                return nil
            }
            return submenu
        }
        #expect(submenus.map(\.action) == [.addToPlaylist, .goToArtist, .copy])
        #expect(submenus.allSatisfy { !$0.sections.flatMap(\.self).isEmpty })
    }
}
