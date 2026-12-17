//
//  MenuPreview.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import UIKit

/// The only place that builds a `UITargetedPreview` (lint rule
/// `targeted-preview-in-helper`).
@MainActor
enum MenuPreview {
    /// Returns nil for a cell that is no longer in a window, so the menu
    /// fades out instead. A fold or a size-class change replaces the root
    /// while a menu is open, and UIKit then asks for the dismissal preview of
    /// a row that has left the window; `UITargetedPreview` raises for that.
    ///
    /// The configuration's identifier is an `IndexPath`, or a `MenuItemID`
    /// that `locate` turns into the row's current index path, so the
    /// preview finds its row after the list moved.
    static func targetedPreview(
        for configuration: UIContextMenuConfiguration,
        in tableView: UITableView,
        backgroundColor: UIColor = .secondarySystemBackground,
        locate: ((MenuItemID) -> IndexPath?)? = nil,
    ) -> UITargetedPreview? {
        let indexPath: IndexPath? = if let indexPath = configuration.identifier as? IndexPath {
            indexPath
        } else if let locate, let itemID = MenuItemID(identifier: configuration.identifier) {
            locate(itemID)
        } else {
            nil
        }
        guard let indexPath,
              let cell = tableView.cellForRow(at: indexPath),
              cell.window != nil
        else {
            return nil
        }

        let parameters = UIPreviewParameters()
        parameters.backgroundColor = backgroundColor
        // A row runs on under the sidebar and the bars at the side; the
        // preview shows the part beside them.
        let sides = UIEdgeInsets(top: 0, left: cell.safeAreaInsets.left, bottom: 0, right: cell.safeAreaInsets.right)
        parameters.visiblePath = UIBezierPath(
            roundedRect: cell.bounds.inset(by: sides),
            cornerRadius: 14,
        )
        return UITargetedPreview(view: cell, parameters: parameters)
    }

    /// A dragged row's lift and cancel shape: the long-press menu's rounded
    /// row, beside the bars at the side (plan §8.6).
    static func dragParameters(for cell: UIView, cornerRadius: CGFloat = 14) -> UIDragPreviewParameters {
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .secondarySystemBackground
        let sides = UIEdgeInsets(top: 0, left: cell.safeAreaInsets.left, bottom: 0, right: cell.safeAreaInsets.right)
        parameters.visiblePath = UIBezierPath(roundedRect: cell.bounds.inset(by: sides), cornerRadius: cornerRadius)
        return parameters
    }

    /// A dragged cover's shape inside its cell, as its long-press preview.
    static func dragParameters(forCover view: UIView, in cell: UIView, cornerRadius: CGFloat) -> UIDragPreviewParameters {
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: view.convert(view.bounds, to: cell), cornerRadius: cornerRadius)
        return parameters
    }

    /// A preview of one view of a cell, such as an album cover on a shelf,
    /// clipped to its rounded corners. Nil when the view has left its window.
    static func targetedPreview(for view: UIView, cornerRadius: CGFloat) -> UITargetedPreview? {
        guard view.window != nil else {
            return nil
        }
        let parameters = UIPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: view.bounds, cornerRadius: cornerRadius)
        return UITargetedPreview(view: view, parameters: parameters)
    }
}
