import Foundation

nonisolated enum ChineseScriptSearchNormalizer {
    enum Script {
        case simplified
        case traditional
    }

    static func convert(_ text: String, to script: Script) -> String {
        let transform: CFString = script == .simplified ? "Hant-Hans" as CFString : "Hans-Hant" as CFString
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, transform, false)
        return mutable as String
    }

    static func convertToSystemScript(_ text: String) -> String {
        guard let preferred = Locale.preferredLanguages.first else {
            return text
        }
        let locale = Locale(identifier: preferred)
        guard locale.language.languageCode?.identifier == "zh" else {
            return text
        }
        let script: Script = locale.language.script?.identifier == "Hant" ? .traditional : .simplified
        return convert(text, to: script)
    }

    static func searchForms(for text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return []
        }

        var orderedForms: [String] = []
        var seen: Set<String> = []

        for candidate in [trimmed, convert(trimmed, to: .simplified), convert(trimmed, to: .traditional)] {
            let key = canonicalSearchKey(candidate)
            if !key.isEmpty, seen.insert(key).inserted {
                orderedForms.append(candidate)
            }
        }

        return orderedForms
    }

    static func canonicalSearchKey(_ text: String) -> String {
        convert(text, to: .simplified)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

nonisolated enum SearchTextMatcher {
    static func matches(_ text: String, query: String) -> Bool {
        matches(text, queryForms: normalizedQueryForms(for: query))
    }

    static func matches(_ text: String, queryForms: [String]) -> Bool {
        guard !text.isEmpty, !queryForms.isEmpty else {
            return false
        }

        let candidateForms = normalizedQueryForms(for: text)
        return candidateForms.contains { candidate in
            queryForms.contains { candidate.contains($0) }
        }
    }

    static func highlightRanges(in text: String, query: String) -> [NSRange] {
        let queryForms = normalizedQueryForms(for: query)
        guard !text.isEmpty, !queryForms.isEmpty else {
            return []
        }

        let originalLength = (text as NSString).length
        let candidateForms = ChineseScriptSearchNormalizer.searchForms(for: text)
            .compactMap { candidate -> String? in
                guard (candidate as NSString).length == originalLength else {
                    return nil
                }
                return ChineseScriptSearchNormalizer.canonicalSearchKey(candidate)
            }

        var ranges: [NSRange] = []
        var seen: Set<NSRange> = []

        for candidate in candidateForms {
            let candidateNSString = candidate as NSString
            for queryForm in queryForms {
                var searchStart = 0
                while searchStart < candidateNSString.length {
                    let range = candidateNSString.range(
                        of: queryForm,
                        range: NSRange(location: searchStart, length: candidateNSString.length - searchStart),
                    )
                    guard range.location != NSNotFound else {
                        break
                    }
                    if seen.insert(range).inserted {
                        ranges.append(range)
                    }
                    searchStart = range.location + max(range.length, 1)
                }
            }
        }

        return ranges.sorted { ($0.location, $0.length) < ($1.location, $1.length) }
    }

    static func normalizedQueryForms(for query: String) -> [String] {
        ChineseScriptSearchNormalizer.searchForms(for: query)
            .map(ChineseScriptSearchNormalizer.canonicalSearchKey)
            .filter { !$0.isEmpty }
    }
}
