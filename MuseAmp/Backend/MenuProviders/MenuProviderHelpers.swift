//
//  MenuProviderHelpers.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import UIKit

enum MenuSectionProvider {
    static func inline(_ children: [UIMenuElement]) -> UIMenu? {
        guard !children.isEmpty else {
            return nil
        }

        return UIMenu(options: .displayInline, children: children)
    }
}

/// The only place that builds a `UITargetedPreview` (lint rule
/// `targeted-preview-in-helper`).
@MainActor
enum CellContextMenuPreviewHelper {
    /// Returns nil for a cell that is no longer in a window, so the menu
    /// fades out instead. A fold or a size-class change replaces the root
    /// while a menu is open, and UIKit then asks for the dismissal preview of
    /// a row that has left the window; `UITargetedPreview` raises for that.
    static func targetedPreview(
        for configuration: UIContextMenuConfiguration,
        in tableView: UITableView,
        backgroundColor: UIColor = .secondarySystemBackground,
    ) -> UITargetedPreview? {
        guard let indexPath = configuration.identifier as? IndexPath,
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

enum DownloadMenuProvider {
    static func downloadAllAction(
        allDownloaded: Bool,
        onDownload: @escaping () -> Void,
    ) -> UIAction {
        guard !allDownloaded else {
            return UIAction(
                title: String(localized: "All Downloaded"),
                image: UIImage(systemName: "checkmark.circle.fill"),
                attributes: .disabled,
            ) { _ in }
        }
        return UIAction(
            title: String(localized: "Download All Songs"),
            image: UIImage(systemName: "arrow.down.circle"),
        ) { _ in
            onDownload()
        }
    }
}

enum CopyMenuProvider {
    static func menu(children: [UIMenuElement]) -> UIMenu {
        UIMenu(
            title: String(localized: "Copy"),
            image: UIImage(systemName: "square.on.square"),
            children: children,
        )
    }

    static func copyAction(
        title: String,
        subtitle: String? = nil,
        symbol: String,
        value: String,
        onCopy: (() -> Void)? = nil,
    ) -> UIAction {
        UIAction(title: title, subtitle: subtitle, image: UIImage(systemName: symbol)) { _ in
            UIPasteboard.general.string = value
            onCopy?()
        }
    }

    static func albumMenu(
        albumName: String,
        artistName: String,
        songNames: [String] = [],
    ) -> UIMenu {
        menu(children: [
            copyAction(
                title: String(localized: "Copy Album Name"),
                subtitle: albumName,
                symbol: "square.on.square",
                value: albumName,
            ),
            copyAction(
                title: String(localized: "Copy Artist Name"),
                subtitle: artistName,
                symbol: "person.text.rectangle",
                value: artistName,
            ),
            copyAction(
                title: String(localized: "Copy All Song Names"),
                subtitle: songNames.first,
                symbol: "textformat",
                value: songNames.joined(separator: "\n"),
            ),
        ])
    }
}
