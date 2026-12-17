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
