import Foundation

nonisolated enum TrackTitleSanitizer {
    private struct TrailingPattern {
        let key: String
        let trimmedPrefix: String
    }

    private static let bracketPairs: [(open: Character, close: Character)] = [
        ("(", ")"),
        ("（", "）"),
        ("[", "]"),
        ("【", "】"),
    ]

    private static let lock = NSLock()
    private nonisolated(unsafe) static var trailingPatternCounts: [String: Int] = [:]

    static func refresh(titles: [String]) {
        var counts: [String: Int] = [:]

        for title in titles {
            var remainingTitle = title
            var seenKeys = Set<String>()

            while let pattern = trailingPattern(in: remainingTitle) {
                seenKeys.insert(pattern.key)
                remainingTitle = pattern.trimmedPrefix
            }

            for key in seenKeys {
                counts[key, default: 0] += 1
            }
        }

        lock.withLock {
            trailingPatternCounts = counts
        }
    }

    static func sanitize(_ title: String, forceEnabled: Bool? = nil) -> String {
        guard forceEnabled ?? AppPreferences.isCleanSongTitleEnabled else {
            return title
        }

        let patternCounts = lock.withLock { trailingPatternCounts }

        var remainingTitle = title
        while let pattern = trailingPattern(in: remainingTitle),
              patternCounts[pattern.key, default: 0] >= 2
        {
            remainingTitle = pattern.trimmedPrefix
        }

        let trimmed = remainingTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? title : trimmed
    }

    private static func trailingPattern(in title: String) -> TrailingPattern? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            return nil
        }

        return bracketTrailingPattern(in: trimmedTitle) ?? dashTrailingPattern(in: trimmedTitle)
    }

    private static func bracketTrailingPattern(in title: String) -> TrailingPattern? {
        guard let lastCharacter = title.last,
              let pair = bracketPairs.first(where: { $0.close == lastCharacter }),
              let closeIndex = title.indices.last
        else {
            return nil
        }

        guard let openIndex = matchingOpenBracket(
            in: title,
            closeIndex: closeIndex,
            open: pair.open,
            close: pair.close,
        ) else {
            return nil
        }

        let contentStart = title.index(after: openIndex)
        let content = String(title[contentStart ..< closeIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(title[..<openIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, !prefix.isEmpty else {
            return nil
        }

        return TrailingPattern(
            key: "bracket:\(ChineseScriptSearchNormalizer.canonicalSearchKey(content))",
            trimmedPrefix: prefix,
        )
    }

    private static func dashTrailingPattern(in title: String) -> TrailingPattern? {
        guard let separatorRange = title.range(of: " - ", options: .backwards) else {
            return nil
        }

        let suffix = String(title[separatorRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(title[..<separatorRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !suffix.isEmpty, !prefix.isEmpty else {
            return nil
        }

        return TrailingPattern(
            key: "dash:\(ChineseScriptSearchNormalizer.canonicalSearchKey(suffix))",
            trimmedPrefix: prefix,
        )
    }

    private static func matchingOpenBracket(
        in title: String,
        closeIndex: String.Index,
        open: Character,
        close: Character,
    ) -> String.Index? {
        var index = closeIndex
        var depth = 0

        while true {
            let character = title[index]
            if character == close {
                depth += 1
            } else if character == open {
                depth -= 1
                if depth == 0 {
                    return index
                }
            }

            guard index > title.startIndex else {
                return nil
            }
            index = title.index(before: index)
        }
    }
}

extension String {
    nonisolated var sanitizedTrackTitle: String {
        TrackTitleSanitizer.sanitize(self)
    }
}
