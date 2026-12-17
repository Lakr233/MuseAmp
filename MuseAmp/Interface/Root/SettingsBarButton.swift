//
//  SettingsBarButton.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

/// The gear that opens Settings from the root pages of the tab layout
/// (LIBRARY_UI_DESIGN 2.1). It shows the active download count, which the
/// Settings tab used to carry.
@MainActor
enum SettingsBarButton {
    /// Titled, so the system overflow of a vertical bar names it; the
    /// first item to go there when the bar is short of room (plan §9.2).
    static func make(action: @escaping () -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem(
            title: String(localized: "Settings"),
            image: UIImage(systemName: "gearshape"),
            primaryAction: UIAction { _ in action() },
        )
        item.accessibilityLabel = String(localized: "Settings")
        item.accessibilityIdentifier = "nav.settings"
        item.yieldsToOverflow()
        return item
    }

    /// A number on the gear from iOS 26; before that the gear gains a dot,
    /// and VoiceOver reads the count.
    static func showDownloads(count: Int, on item: UIBarButtonItem) {
        if #available(iOS 26.0, *) {
            item.badge = count > 0 ? .count(count) : nil
        } else {
            item.image = UIImage(systemName: count > 0 ? "gear.badge" : "gearshape")
        }
        item.accessibilityValue = switch count {
        case 0: nil
        case 1: String(localized: "1 download in progress")
        default: String(localized: "\(count) downloads in progress")
        }
    }
}
