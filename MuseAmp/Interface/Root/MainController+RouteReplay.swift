//
//  MainController+RouteReplay.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

// MARK: - Carrying Navigation Across a Root Swap

extension MainController {
    /// The outgoing root's navigation as values, read before its teardown.
    func navigationState(in layoutMode: LayoutMode?) -> RootNavigationState? {
        switch layoutMode {
        case .compact:
            compactTabBarControllerIfLoaded?.navigationState
        case .relaxed, .catalyst:
            sidebarNavigationState
        case nil:
            nil
        }
    }

    /// The sidebar layout in the tab layout's terms. Every destination it
    /// has built is a section; the entry on screen is written last, so a
    /// sidebar playlist or Downloads wins over the destination it shares a
    /// section with. Other playlists and a hidden Downloads page are left
    /// out: the tab layout has nowhere to keep them beside the section.
    private var sidebarNavigationState: RootNavigationState {
        var state = RootNavigationState(selectedSection: selectedDestination)
        for (destination, navigationController) in contentNavigationControllers where destination != .downloads {
            state.sections[destination] = RouteReplay.capture(navigationController)
        }

        let selected: (RootDestination, SectionNavigationState)
        if let selectedPlaylistID {
            let captured = playlistNavigationControllers[selectedPlaylistID].map(RouteReplay.capture)
            selected = RootNavigationState.section(
                forSidebarPlaylist: selectedPlaylistID,
                playlistScroll: captured?.rootScroll,
                pages: captured?.pages ?? [],
            )
        } else {
            let captured = contentNavigationControllers[selectedDestination].map(RouteReplay.capture)
            selected = RootNavigationState.section(
                forSidebarDestination: selectedDestination,
                rootScroll: captured?.rootScroll,
                pages: captured?.pages ?? [],
            )
        }
        state.selectedSection = selected.0
        state.sections[selected.0] = selected.1
        return state
    }

    /// Shows the tab layout's navigation in the sidebar layout about to be
    /// installed. Sections off screen are rebuilt in their own sidebar
    /// destinations.
    func applySidebarNavigationState(_ state: RootNavigationState) {
        for (section, sectionState) in state.sections where section != state.selectedSection {
            let navigationController = contentNavigationControllers[section]
                ?? (sectionState.pages.isEmpty ? nil : contentNavigationController(for: section))
            guard let navigationController else { continue }
            RouteReplay.replay(
                sectionState,
                on: navigationController,
                environment: environment,
                scrollRestoration: .loadedPagesOnly,
            )
        }

        let placement = RootNavigationState.sidebarPlacement(for: state.selectedSection, state: state.selectedState)
        switch placement {
        case let .playlist(playlistID, sectionState)
            where environment.playlistStore.playlist(for: playlistID) != nil:
            selectedPlaylistID = playlistID
            replayOnScreen(sectionState, on: playlistNavigationController(for: playlistID))
        case .playlist:
            showSidebarDestination(.playlistList, state: SectionNavigationState())
        case let .destination(destination, sectionState):
            showSidebarDestination(destination, state: sectionState)
        }
    }

    private func showSidebarDestination(_ destination: RootDestination, state: SectionNavigationState) {
        selectedPlaylistID = nil
        selectedDestination = destination
        replayOnScreen(state, on: contentNavigationController(for: destination))
    }

    private func replayOnScreen(_ state: SectionNavigationState, on navigationController: UINavigationController) {
        RouteReplay.replay(
            state,
            on: navigationController,
            environment: environment,
            scrollRestoration: .allPages,
        )
    }

    /// Ends Select mode on the outgoing root's lists. The marked rows are
    /// not carried, and a list left in Select mode would come back with
    /// nothing marked.
    func endSelectionOnRootLists(in layoutMode: LayoutMode?) {
        switch layoutMode {
        case .compact:
            compactTabBarControllerIfLoaded?.endSelectionOnRootLists()
        case .relaxed, .catalyst:
            let navigationControllers = Array(contentNavigationControllers.values)
                + Array(playlistNavigationControllers.values)
            for navigationController in navigationControllers {
                guard let root = navigationController.viewControllers.first, root.isEditing else { continue }
                root.setEditing(false, animated: false)
            }
        case nil:
            break
        }
    }

    // MARK: - Settings Across a Root Swap

    /// Opens Settings, or Downloads in it, as the sheet once the swap to
    /// `mode` has finished, unless something else is up by then. For a
    /// sidebar page the new layout keeps as a sheet.
    func presentSettingsSheetAfterTransition(_ state: SectionNavigationState, in mode: LayoutMode) {
        let generation = layoutTransitionGeneration
        afterLayoutTransition { [weak self] in
            guard let self,
                  layoutTransitionGeneration == generation,
                  currentLayoutMode == mode,
                  presentedViewController == nil
            else { return }
            presentSettingsSheet(state: state, animated: false)
        }
    }

    private func afterLayoutTransition(_ work: @escaping @MainActor () -> Void) {
        let queued = transitionCoordinator?.animate(
            alongsideTransition: nil,
            completion: { _ in work() },
        ) ?? false
        guard !queued else { return }
        DispatchQueue.main.async(execute: work)
    }
}
