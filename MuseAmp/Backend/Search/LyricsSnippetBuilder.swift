import Foundation

nonisolated struct LyricsSnippetLine: Hashable, Sendable {
    /// No ranges: context line.
    let text: HighlightedText
    /// Nil when the lyrics are not synced.
    let time: TimeInterval?
    let isMatch: Bool
}

nonisolated struct LyricsPassage: Hashable, Sendable {
    /// Stable inside one song: the index of the first matched line.
    let index: Int
    /// 1 to 3.
    let lines: [LyricsSnippetLine]

    var startTime: TimeInterval? {
        lines.first(where: \.isMatch)?.time
    }

    /// Matched lines only.
    var copyText: String {
        lines.filter(\.isMatch).map(\.text.text).joined(separator: "\n")
    }
}

/// The lines of one song's lyrics as they are shown: synced lines with their
/// times, or plain lines.
nonisolated struct LyricsDisplayLines: Sendable, Equatable {
    let texts: [String]
    /// One per line, or empty when the lyrics are not synced.
    let times: [TimeInterval]

    static let empty = LyricsDisplayLines(texts: [], times: [])

    var isSynced: Bool {
        !times.isEmpty
    }

    func time(at index: Int) -> TimeInterval? {
        index < times.count ? times[index] : nil
    }
}

/// Lines, ranges and times for displayed lyrics hits (SEARCH_DESIGN 2.2).
nonisolated enum LyricsSnippetBuilder {
    /// At most this many matched lines in one passage.
    static let maximumMatchedLines = 3

    /// The lines Now Playing shows for `lyrics`, with the same rules as
    /// `LyricTimelineView.parseLyrics` (without the display-only script
    /// conversion): synced lines with times when the timestamps carry timing,
    /// otherwise the non-empty lines, otherwise plain lines without ID tags.
    static func displayLines(fromLyrics lyrics: String?) -> LyricsDisplayLines {
        guard let trimmed = lyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return .empty
        }
        let timeline = LyricTimeline(lrc: trimmed)
        if timeline.isSynced {
            return LyricsDisplayLines(texts: timeline.lines.map(\.text), times: timeline.lines.map(\.time))
        }
        if !timeline.lines.isEmpty {
            return LyricsDisplayLines(texts: timeline.lines.map(\.text).filter { !$0.isEmpty }, times: [])
        }
        return LyricsDisplayLines(texts: LyricParser.plainLines(from: trimmed), times: [])
    }

    /// Distinct passages for every match of `query` in `lines`, best first.
    /// Identical matched lines, such as a repeated chorus, count once and use
    /// their first occurrence.
    static func passages(
        in lines: LyricsDisplayLines,
        query: SearchQuery,
        metadata: [SearchFieldText] = [],
        tier: SearchMatchTier = .exact,
    ) -> [LyricsPassage] {
        passages(in: lines, folded: SearchTextFolder.foldLines(lines.texts), query: query, metadata: metadata, tier: tier)
    }

    /// As above, with lines already folded by the index.
    static func passages(
        in lines: LyricsDisplayLines,
        folded: FoldedLines,
        query: SearchQuery,
        metadata: [SearchFieldText],
        tier: SearchMatchTier,
    ) -> [LyricsPassage] {
        guard folded.lineStarts.count == lines.texts.count else {
            assertionFailure("folded lines do not belong to these lyrics")
            return []
        }
        let matches = SearchMatcher.lyricsMatches(folded, metadata: metadata, query: query, tier: tier)
            .sorted(by: SearchLyricsMatch.isBetter)
        var seen: Set<String> = []
        var passages: [LyricsPassage] = []
        for match in matches {
            // Blank lines inside a match across lines are not shown.
            let matchedLines = match.lines.filter { !isBlank(lines.texts[$0]) }
            guard !matchedLines.isEmpty else {
                continue
            }
            let key = matchedLines.prefix(maximumMatchedLines).map { lines.texts[$0] }.joined(separator: "\n")
            guard seen.insert(key).inserted else {
                continue
            }
            passages.append(passage(for: matchedLines, in: lines, query: query, allowsFuzzy: match.edits > 0))
        }
        return passages
    }

    /// Removes words (or characters, in scripts written without spaces) from
    /// the front so that at most `maximumLeadingCharacters` composed
    /// characters precede the first highlight, adds "…" and shifts the
    /// ranges. Unchanged when the first highlight is close enough already.
    static func truncatingFront(_ text: HighlightedText, maximumLeadingCharacters: Int) -> HighlightedText {
        guard let first = text.ranges.first else {
            return text
        }
        let string = text.text
        let utf16 = string.utf16
        guard let highlightStart = utf16.index(utf16.startIndex, offsetBy: first.location, limitedBy: utf16.endIndex),
              string.distance(from: string.startIndex, to: highlightStart) > maximumLeadingCharacters
        else {
            return text
        }
        var cut = string.index(highlightStart, offsetBy: -max(0, maximumLeadingCharacters), limitedBy: string.startIndex)
            ?? string.startIndex
        // Move forward to the start of a word unless the text there is
        // written without spaces.
        if let character = string[cut...].first, !isUnspaced(character) {
            var index = cut
            while index > string.startIndex, index < highlightStart, !string[string.index(before: index)].isWhitespace {
                index = string.index(after: index)
            }
            cut = index
        }
        while cut < highlightStart, string[cut].isWhitespace {
            cut = string.index(after: cut)
        }
        guard cut > string.startIndex else {
            return text
        }
        let removed = utf16.distance(from: utf16.startIndex, to: cut)
        let ellipsis = "…"
        let shift = (ellipsis as NSString).length - removed
        let ranges = text.ranges.map { NSRange(location: $0.location + shift, length: $0.length) }
        return HighlightedText(text: ellipsis + string[cut...], ranges: ranges)
    }
}

private nonisolated extension LyricsSnippetBuilder {
    /// Highlights across all matched lines, so that a phrase cut off after
    /// `maximumMatchedLines` lines keeps its highlight, then shows the first
    /// lines only.
    static func passage(for allMatchedLines: [Int], in lines: LyricsDisplayLines, query: SearchQuery, allowsFuzzy: Bool) -> LyricsPassage {
        let joined = allMatchedLines.map { lines.texts[$0] }.joined(separator: "\n")
        let matchedLines = allMatchedLines.prefix(maximumMatchedLines)
        let highlighted = SearchMatcher.highlight(joined, query: query, allowsFuzzy: allowsFuzzy, inLyrics: true)

        var snippetLines: [LyricsSnippetLine] = []
        var lineStart = 0
        for line in matchedLines {
            let text = lines.texts[line]
            let length = (text as NSString).length
            let lineRange = NSRange(location: lineStart, length: length)
            let ranges = highlighted.ranges.compactMap { range -> NSRange? in
                let intersection = NSIntersectionRange(range, lineRange)
                guard intersection.length > 0 else {
                    return nil
                }
                return NSRange(location: intersection.location - lineStart, length: intersection.length)
            }
            snippetLines.append(LyricsSnippetLine(
                text: HighlightedText(text: text, ranges: ranges),
                time: lines.time(at: line),
                isMatch: true,
            ))
            lineStart += length + 1
        }

        if matchedLines.count == 1, let line = matchedLines.first {
            if let next = nextNonEmptyLine(after: line, in: lines) {
                snippetLines.append(contextLine(next, in: lines))
            } else if let previous = previousNonEmptyLine(before: line, in: lines) {
                snippetLines.insert(contextLine(previous, in: lines), at: 0)
            }
        }
        return LyricsPassage(index: allMatchedLines[0], lines: snippetLines)
    }

    static func contextLine(_ line: Int, in lines: LyricsDisplayLines) -> LyricsSnippetLine {
        LyricsSnippetLine(text: HighlightedText(text: lines.texts[line]), time: lines.time(at: line), isMatch: false)
    }

    static func nextNonEmptyLine(after line: Int, in lines: LyricsDisplayLines) -> Int? {
        lines.texts.indices.dropFirst(line + 1).first { !isBlank(lines.texts[$0]) }
    }

    static func previousNonEmptyLine(before line: Int, in lines: LyricsDisplayLines) -> Int? {
        lines.texts.indices.prefix(line).last { !isBlank(lines.texts[$0]) }
    }

    static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    static func isUnspaced(_ character: Character) -> Bool {
        character.utf16.first.map(SearchCharacterTable.isUnspaced) ?? false
    }
}
