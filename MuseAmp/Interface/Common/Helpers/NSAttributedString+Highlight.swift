//
//  NSAttributedString+Highlight.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

extension NSAttributedString {
    /// The matched parts in the tint colour and semibold, on the row's own
    /// font. With Increase Contrast on, the tint is too light for small text,
    /// so the matches keep the label colour and are underlined instead.
    convenience init(
        highlighted text: HighlightedText,
        font: UIFont,
        color: UIColor,
        increasesContrast: Bool = UIAccessibility.isDarkerSystemColorsEnabled,
    ) {
        let attributed = NSMutableAttributedString(
            string: text.text,
            attributes: [.font: font, .foregroundColor: color],
        )
        var highlight: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: font.pointSize, weight: .semibold),
            .foregroundColor: UIColor.tintColor,
        ]
        if increasesContrast {
            highlight[.foregroundColor] = UIColor.label
            highlight[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        let fullRange = NSRange(location: 0, length: attributed.length)
        for range in text.ranges {
            let visibleRange = NSIntersectionRange(range, fullRange)
            guard visibleRange.length > 0 else { continue }
            attributed.addAttributes(highlight, range: visibleRange)
        }
        self.init(attributedString: attributed)
    }
}

extension HighlightedText {
    /// Joins row details like `[String].joinedForDisplay`, keeping the
    /// highlights of every part.
    nonisolated static func joinedForDisplay(_ parts: [HighlightedText]) -> HighlightedText {
        let parts = parts.filter { !$0.text.isEmpty }
        guard var joined = parts.first else { return HighlightedText(text: "") }
        for part in parts.dropFirst() {
            let text = [joined.text, part.text].joinedForDisplay
            let partLocation = text.utf16.count - part.text.utf16.count
            guard text.hasPrefix(joined.text), text.hasSuffix(part.text) else {
                joined = HighlightedText(text: text)
                continue
            }
            joined = HighlightedText(
                text: text,
                ranges: joined.ranges
                    + part.ranges.map { NSRange(location: $0.location + partLocation, length: $0.length) },
            )
        }
        return joined
    }
}
