//
//  NonFloatingHeaderTableView.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

/// A plain table whose section headers scroll away with their rows, instead
/// of sticking to the top while the rows pass under them.
///
/// UIKit asks the table `allowsHeaderViewsToFloat` before it pins a header.
/// The selector is not in the public SDK headers, so it is declared here
/// rather than marked `override`; Objective-C dispatch still finds it.
final class NonFloatingHeaderTableView: UITableView {
    @objc var allowsHeaderViewsToFloat: Bool {
        false
    }
}
