//
//  UIBarButtonItem+Duo.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

/// The only place that sets the bar APIs of iOS 27 (lint rule
/// `fold-api-through-helper`, plan §9.2). Vertical bars on the iPhone Duo
/// show a bar item's symbol and move what does not fit to the system
/// overflow, which shows symbol and title; every item that calls these has
/// both. `preferredVerticalBarBehavior` stays at its default and nothing is
/// moved by hand.
extension UIBarButtonItem {
    /// A page's "…" and the selection's: never folded into the system
    /// overflow, which would put a menu inside a menu.
    func keepsOutOfOverflow() {
        #if MUSEAMP_HAS_RESERVED_REGIONS && !targetEnvironment(macCatalyst)
            if #available(iOS 27.1, *) {
                visibilityPriority = .high
            }
        #endif
    }

    /// The Settings gear: the first to go to the overflow when the bar is
    /// short of room.
    func yieldsToOverflow() {
        #if MUSEAMP_HAS_RESERVED_REGIONS && !targetEnvironment(macCatalyst)
            if #available(iOS 27.1, *) {
                visibilityPriority = .low
            }
        #endif
    }
}
