//
//  DocumentText.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import UIKit

/// A bundled Markdown or plain text document, such as the privacy policy and
/// the licenses, split into the blocks it is shown as.
///
/// License texts are wrapped by hand at about 80 columns, carry C comment
/// markers and underline their headings. Shown as they are, each line wraps a
/// second time on a phone, so wrapped lines are joined to paragraphs again.
nonisolated struct DocumentText: Equatable {
    enum Block: Equatable {
        case heading(level: Int, text: String)
        /// `marker` is the bullet or number of a list item, and `level` how
        /// deep the paragraph sits in the list.
        case paragraph(text: String, marker: String?, level: Int)
    }

    private(set) var blocks: [Block] = []

    init(_ source: String) {
        var parser = Parser()
        for line in Self.cleanedLines(of: source) {
            parser.consume(line)
        }
        blocks = parser.finish()
    }
}

// MARK: - Cleaning

private nonisolated extension DocumentText {
    static func cleanedLines(of source: String) -> [String] {
        let lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .components(separatedBy: "\n")
            .map(removingCommentMarkers(from:))

        // A comment block converted to Markdown has a dash on every line,
        // empty ones included. A list never has a dash alone on a line.
        return lines.split(separator: "", omittingEmptySubsequences: false).flatMap { run -> [String] in
            let isCommentGutter = run.contains("-") && run.allSatisfy { $0 == "-" || $0.hasPrefix("- ") }
            return (isCommentGutter ? run.map { String($0.dropFirst(2)) } : Array(run)) + [""]
        }
    }

    static func removingCommentMarkers(from line: String) -> String {
        var line = line
        if line.hasPrefix("/*") {
            line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        if line.trimmingCharacters(in: .whitespaces) == "*/" {
            line = ""
        }
        while line.last?.isWhitespace == true {
            line.removeLast()
        }
        return line
    }
}

private nonisolated extension String {
    var indentation: Int {
        prefix(while: \.isWhitespace).count
    }
}

// MARK: - Parsing

private nonisolated extension DocumentText {
    struct Parser {
        /// An open list item: the indentation of its marker in the source.
        private struct ListItem {
            let indentation: Int
            let level: Int
        }

        private var blocks: [Block] = []
        private var paragraph: [String] = []
        private var marker: String?
        private var level = 0
        private var listItems: [ListItem] = []

        mutating func consume(_ line: String) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty {
                flush()
                return
            }
            if let heading = Self.markdownHeading(in: text) {
                flush()
                listItems = []
                blocks.append(heading)
                return
            }
            if Self.isRule(text) {
                if paragraph.count == 1, marker == nil {
                    // An underlined title.
                    blocks.append(.heading(level: 3, text: paragraph[0]))
                    paragraph = []
                    listItems = []
                }
                flush()
                return
            }
            if let item = Self.listItem(in: text) {
                flush()
                begin(item, indentation: line.indentation)
                return
            }
            if paragraph.isEmpty {
                beginParagraph(indentation: line.indentation)
            }
            paragraph.append(text)
        }

        mutating func finish() -> [Block] {
            flush()
            return blocks
        }

        private mutating func begin(_ item: (marker: String, text: String), indentation: Int) {
            listItems.removeAll { $0.indentation >= indentation }
            // Lettered points belong to the numbered clause above them, also
            // where the source gives both the same indentation.
            level = listItems.count
            listItems.append(ListItem(indentation: indentation, level: level))
            marker = item.marker
            paragraph = item.text.isEmpty ? [] : [item.text]
        }

        private mutating func beginParagraph(indentation: Int) {
            guard marker == nil else { return }
            // Titles centred with spaces are not part of a list.
            listItems.removeAll { $0.indentation >= indentation || indentation > 12 }
            level = listItems.count
        }

        private mutating func flush() {
            defer {
                paragraph = []
                marker = nil
            }
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(text: Self.joined(paragraph), marker: marker, level: level))
        }

        static func markdownHeading(in text: String) -> Block? {
            let level = text.prefix(while: { $0 == "#" }).count
            guard (1 ... 6).contains(level), text.dropFirst(level).first == " " else { return nil }
            return .heading(level: level, text: text.dropFirst(level).trimmingCharacters(in: .whitespaces))
        }

        static func isRule(_ text: String) -> Bool {
            let line = text.hasPrefix("\\") ? text.dropFirst() : text[...]
            guard line.count >= 3, let first = line.first, "=-*_".contains(first) else { return false }
            return line.allSatisfy { $0 == first }
        }

        static func listItem(in text: String) -> (marker: String, text: String)? {
            guard let space = text.firstIndex(of: " ") else { return nil }
            let marker = text[..<space]
            let rest = text[space...].trimmingCharacters(in: .whitespaces)
            if ["*", "-", "+", "•"].contains(marker) {
                return ("•", rest)
            }
            let isNumber = marker.last == "." && (2 ... 3).contains(marker.count)
                && marker.dropLast().allSatisfy(\.isNumber)
            let isLetter = marker.last == ")" && marker.dropLast().drop(while: { $0 == "(" }).count == 1
                && marker.dropLast().last?.isLetter == true
            return isNumber || isLetter ? (String(marker), rest) : nil
        }

        /// Joins wrapped lines. A line that ends well before the margin was
        /// ended on purpose, such as a copyright line, and keeps its break.
        static func joined(_ lines: [String]) -> String {
            let margin = lines.count > 3 ? lines.map(\.count).max() ?? 80 : 80
            var text = lines[0]
            for (line, next) in zip(lines, lines.dropFirst()) {
                let nextWordLength = next.prefix { !$0.isWhitespace }.count
                let endsEarly = line.count + 1 + nextWordLength <= margin * 7 / 10
                let startsAnew = next.first?.isLowercase != true || next.hasPrefix("http")
                let keepsBreak = startsAnew && (endsEarly || line.hasSuffix(":"))
                text += keepsBreak ? "\u{2028}" : " "
                text += next
            }
            return text
        }
    }
}

// MARK: - Styling

extension DocumentText {
    private static let listIndent: CGFloat = 24

    /// The document in the system text styles, sized for `traits`.
    @MainActor
    func attributedString(compatibleWith traits: UITraitCollection) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "\n"))
            }
            result.append(Self.attributedString(for: block, isFirst: index == 0, traits: traits))
        }
        return result
    }

    @MainActor
    private static func attributedString(
        for block: Block,
        isFirst: Bool,
        traits: UITraitCollection,
    ) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        switch block {
        case let .heading(level, text):
            let textStyle: UIFont.TextStyle = switch level {
            case 1: .title1
            case 2: .title2
            default: .headline
            }
            let font = UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: traits)
            style.paragraphSpacingBefore = isFirst ? 0 : font.lineHeight * (level <= 2 ? 1 : 0.5)
            style.paragraphSpacing = font.lineHeight * 0.3
            return NSAttributedString(string: text, attributes: [
                .font: font.bold,
                .foregroundColor: UIColor.label,
                .paragraphStyle: style,
                .accessibilityTextHeadingLevel: level,
            ])

        case let .paragraph(text, marker, level):
            let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
            let scale = min(UIFontMetrics(forTextStyle: .body).scaledValue(for: 1, compatibleWith: traits), 1.5)
            // Deep levels would leave too little width on a phone.
            let indent = listIndent * scale * CGFloat(min(level, 2))
            style.lineSpacing = font.lineHeight * 0.1
            style.paragraphSpacing = font.lineHeight * 0.5
            style.firstLineHeadIndent = indent
            style.headIndent = indent
            var string = text
            if let marker {
                let hang = listIndent * scale
                style.headIndent = indent + hang
                style.tabStops = [NSTextTab(textAlignment: .natural, location: indent + hang)]
                string = "\(marker)\t\(text)"
            }
            return NSAttributedString(string: string, attributes: [
                .font: font,
                .foregroundColor: UIColor.label,
                .paragraphStyle: style,
            ])
        }
    }
}

private extension UIFont {
    var bold: UIFont {
        guard let descriptor = fontDescriptor.withSymbolicTraits(.traitBold) else { return self }
        return UIFont(descriptor: descriptor, size: 0)
    }
}
