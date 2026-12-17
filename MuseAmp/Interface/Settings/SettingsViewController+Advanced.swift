//
//  SettingsViewController+Advanced.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import ConfigurableKit
import UIKit

extension SettingsViewController {
    func makeAdvancedPageObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "gearshape.2",
            title: "Advanced",
            explain: "Play and search history, logs, privacy policy, and licenses.",
            ephemeralAnnotation: .page { [environment] in
                SettingsViewController(environment: environment, page: .advanced)
            },
        )
    }

    /// Turning it off asks first, then deletes the play history; no plays
    /// are recorded until it is turned back on.
    func makePlayHistoryObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "clock.arrow.circlepath",
            title: "Play History",
            explain: "Used to sort by Recently Played. Stored only on this device.",
            key: environment.playHistoryStore.enabledKey,
            defaultValue: true,
            annotation: ConfirmingToggleAnnotation { [weak self] decide in
                guard let self else {
                    decide(false)
                    return
                }
                confirmTurningOffPlayHistory(decide)
            },
        )
    }

    /// While it is off, searches are not kept and the Search screen lists
    /// none; the kept ones show again when it is turned back on.
    func makeSearchHistoryObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "magnifyingglass",
            title: "Search History",
            explain: "Keep recent searches and show them on the Search screen. Stored only on this device.",
            key: AppPreferences.searchHistoryEnabledKey,
            defaultValue: true,
            annotation: .toggle,
        )
    }

    func confirmTurningOffPlayHistory(_ decide: @escaping ConfirmingToggleView.Decision) {
        ConfirmationAlertPresenter.present(
            on: self,
            title: String(localized: "Delete Play History?"),
            message: String(localized: "The play history on this device is deleted, and new plays are not recorded while this is off. This cannot be undone."),
            confirmTitle: String(localized: "Delete"),
            confirmStyle: .destructive,
            onCancel: { decide(false) },
            onConfirm: { [environment] in
                decide(true)
                environment.playHistoryStore.clear()
            },
        )
    }
}
