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
    /// destinations. Returns the Settings pages to open as a sheet when the
    /// Settings tab was on screen and Settings is a sheet here.
    func applySidebarNavigationState(_ state: RootNavigationState) -> SectionNavigationState? {
        let settingsOpensAsSheet = Self.settingsOpensAsSheet
        for (section, sectionState) in state.sections where section != state.selectedSection {
            if section == .settings, settingsOpensAsSheet {
                continue
            }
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

        let placement = RootNavigationState.sidebarPlacement(
            for: state.selectedSection,
            state: state.selectedState,
            settingsOpensAsSheet: settingsOpensAsSheet,
        )
        switch placement {
        case let .playlist(playlistID, sectionState)
            where environment.playlistStore.playlist(for: playlistID) != nil:
            selectedPlaylistID = playlistID
            replayOnScreen(sectionState, on: playlistNavigationController(for: playlistID))
        case .playlist:
            showSidebarDestination(.playlistList, state: SectionNavigationState())
        case let .destination(destination, sectionState):
            showSidebarDestination(destination, state: sectionState)
        case let .settingsSheet(sectionState):
            // The sidebar keeps its own entry beneath the sheet.
            revalidateSidebarDestination()
            return sectionState
        }
        return nil
    }

    private func showSidebarDestination(_ destination: RootDestination, state: SectionNavigationState) {
        selectedPlaylistID = nil
        selectedDestination = destination
        revalidateSidebarDestination()
        guard selectedDestination == destination else { return }
        replayOnScreen(state, on: contentNavigationController(for: destination))
    }

    /// Moves off a destination the sidebar no longer lists, such as Search
    /// after the server was removed while the tab layout was up.
    private func revalidateSidebarDestination() {
        guard selectedPlaylistID == nil else { return }
        let fallback = SidebarViewController.fallbackDestination(
            for: selectedDestination,
            isPlaylistSelected: false,
            isSearchAvailable: AppPreferences.currentSubsonicConfiguration != nil,
        )
        if let fallback {
            selectedDestination = fallback
        }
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

    // MARK: - Settings Sheet and Settings Tab

    /// The Settings sheet, when folding can turn it into the Settings tab:
    /// it is up and settled, nothing covers it, and every page in it can be
    /// rebuilt. Otherwise it stays up over the tab layout, as every sheet
    /// does.
    var carriableSettingsSheet: UINavigationController? {
        guard let sheet = settingsSheetNavigationController,
              presentedViewController === sheet,
              !sheet.isBeingPresented,
              !sheet.isBeingDismissed,
              sheet.presentedViewController == nil,
              RouteReplay.capture(sheet).pages.count == sheet.viewControllers.count - 1
        else { return nil }
        return sheet
    }

    /// Takes the Settings sheet away once the fold has finished; the
    /// Settings tab shows the same pages beneath it by then.
    func dismissSettingsSheetAfterTransition(_ sheet: UINavigationController) {
        let generation = layoutTransitionGeneration
        afterLayoutTransition { [weak self, weak sheet] in
            guard let self, let sheet,
                  layoutTransitionGeneration == generation,
                  presentedViewController === sheet,
                  !sheet.isBeingDismissed
            else { return }
            sheet.dismiss(animated: false)
        }
    }

    /// Opens the Settings tab's pages as the Settings sheet once the
    /// unfold has finished, unless something else is up by then.
    func presentSettingsSheetAfterTransition(_ state: SectionNavigationState) {
        let generation = layoutTransitionGeneration
        afterLayoutTransition { [weak self] in
            guard let self,
                  layoutTransitionGeneration == generation,
                  currentLayoutMode == .relaxed,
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
