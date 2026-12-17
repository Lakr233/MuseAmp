//
//  MenuProviderHelpers.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import UIKit

/// What the Now Playing lyric line menu still builds itself.
enum MenuSectionProvider {
    static func inline(_ children: [UIMenuElement]) -> UIMenu? {
        guard !children.isEmpty else {
            return nil
        }

        return UIMenu(options: .displayInline, children: children)
    }
}

enum CopyMenuProvider {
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
}
