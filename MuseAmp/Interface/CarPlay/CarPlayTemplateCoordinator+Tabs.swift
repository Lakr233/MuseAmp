//
//  CarPlayTemplateCoordinator+Tabs.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/14.
//

#if canImport(CarPlay) && !targetEnvironment(macCatalyst)
    import CarPlay
    import UIKit

    /// The tab strip atop the root list: a tile per tab with the iPhone tab
    /// bar's symbol on it and the tab name under it, the chosen tab's tile
    /// filled. From iOS 26 the tiles are the list's header grid buttons,
    /// which the car draws above everything else in the list; earlier cars
    /// show them as the list's first row. Choosing a tile swaps the root
    /// list's content in place, so nothing is pushed.
    extension CarPlayTemplateCoordinator {
        /// Whether the strip sits in the list's header, where it takes none
        /// of the list's rows.
        static var tabStripIsHeader: Bool {
            if #available(iOS 26.0, *) {
                return true
            }
            return false
        }

        /// The root list's limits, less the row the strip takes when it is
        /// one.
        var rootContentLimits: CarPlayListLimits {
            Self.tabStripIsHeader ? limits : limits.reserving(items: 1, sections: 1)
        }

        /// The iPhone tab bar's symbol for a tab. Now Playing has no tab on
        /// iPhone; it takes the symbol of the player's queue.
        static func tabSymbolName(for tab: CarPlayRootTab) -> String {
            switch tab {
            case .nowPlaying: "list.bullet"
            case .albums: "square.stack"
            case .songs: "music.note"
            case .playlists: "music.note.list"
            }
        }

        func selectTab(at index: Int) {
            guard let root = rootList else { return }
            let changed = tabSelection.select(at: index)
            root.source = ListSource(tab: tabSelection.selectedTab)
            let content = content(for: root)
            // Sort order can change on iPhone, so choosing the tab already
            // shown brings it up to date.
            guard changed || content != root.appliedContent else { return }
            AppLog.info(self, "selectTab tab=\(tabSelection.selectedTab) changed=\(changed)")
            apply(content, to: root)
        }

        /// Puts the strip on the root template for the selected tab.
        /// Returns the sections that go above the content.
        func tabStripSections(for content: CarPlayListContent, in template: CPListTemplate) -> [CPListSection] {
            if #available(iOS 26.0, *), Self.tabStripIsHeader {
                template.headerGridButtons = makeTabGridButtons()
                return emptySections(for: content)
            }
            return [CPListSection(items: [makeTabRow()])] + emptySections(for: content)
        }

        /// The car draws the header grid from the top edge of the screen
        /// when there is no navigation bar above it, so the tile keeps a
        /// margin there.
        @available(iOS 26.0, *)
        private func makeTabGridButtons() -> [CPGridButton] {
            let size = CPListTemplate.maximumGridButtonImageSize
            let insets = UIEdgeInsets(
                top: (size.height * 0.16).rounded(),
                left: (size.width * 0.1).rounded(),
                bottom: (size.height * 0.04).rounded(),
                right: (size.width * 0.1).rounded(),
            )
            let selection = tabSelection
            return selection.tabs.enumerated().map { index, tab in
                let image = CarPlayTabImageRenderer.tabImage(
                    symbolName: Self.tabSymbolName(for: tab),
                    isSelected: index == selection.selectedIndex,
                    size: size,
                    insets: insets,
                    traitCollection: interfaceController.carTraitCollection,
                )
                return CPGridButton(titleVariants: [tab.title], image: image) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.selectTab(at: index)
                    }
                }
            }
        }

        /// The strip as a row of images, named beneath from iOS 17.4.
        private func makeTabRow() -> CPListImageRowItem {
            let size = CPListImageRowItem.maximumImageSize
            let selection = tabSelection
            let images = selection.tabs.enumerated().map { index, tab in
                CarPlayTabImageRenderer.tabImage(
                    symbolName: Self.tabSymbolName(for: tab),
                    isSelected: index == selection.selectedIndex,
                    size: size,
                    traitCollection: interfaceController.carTraitCollection,
                )
            }
            let item = if #available(iOS 17.4, *) {
                CPListImageRowItem(text: "", images: images, imageTitles: selection.tabs.map(\.title))
            } else {
                CPListImageRowItem(text: "", images: images)
            }
            item.handler = { _, completion in
                completion()
            }
            item.listImageRowHandler = { [weak self] _, index, completion in
                self?.selectTab(at: index)
                completion()
            }
            return item
        }

        /// The list draws its empty message only while it has no rows and
        /// no header buttons, so under the strip the message is a row.
        private func emptySections(for content: CarPlayListContent) -> [CPListSection] {
            guard content.isEmpty, let emptyTitle = content.emptyTitle else {
                return []
            }
            let item = CPListItem(text: emptyTitle, detailText: content.emptySubtitle)
            item.isEnabled = false
            return [CPListSection(items: [item])]
        }
    }
#endif
