//
//  Extension+UIFont.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

extension UIFont {
    /// `size` at the default text size, growing and shrinking with `textStyle`.
    static func scaled(
        _ size: CGFloat,
        weight: UIFont.Weight = .regular,
        relativeTo textStyle: UIFont.TextStyle,
    ) -> UIFont {
        UIFontMetrics(forTextStyle: textStyle).scaledFont(for: .systemFont(ofSize: size, weight: weight))
    }

    static func scaledMonospacedDigits(_ size: CGFloat, relativeTo textStyle: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: textStyle)
            .scaledFont(for: .monospacedDigitSystemFont(ofSize: size, weight: .regular))
    }

    // MARK: - Media rows

    static var rowTitle: UIFont {
        scaled(16, relativeTo: .body)
    }

    static var rowSubtitle: UIFont {
        scaled(13, relativeTo: .footnote)
    }

    static var rowTime: UIFont {
        scaledMonospacedDigits(13, relativeTo: .footnote)
    }
}
