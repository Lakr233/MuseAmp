import Foundation

/// Highlight ranges (SEARCH_DESIGN 3.7), computed on the displayed string.
nonisolated extension SearchMatcher {
    /// Ranges per SEARCH_DESIGN 3.7. Pass `allowsFuzzy` only for hits of the
    /// fuzzy tier.
    static func highlight(_ text: String, query: SearchQuery, allowsFuzzy: Bool = false) -> HighlightedText {
        highlight(text, query: query, allowsFuzzy: allowsFuzzy, inLyrics: false)
    }

    /// - Every occurrence of the phrase. If the phrase does not occur, every
    ///   occurrence of each term; joined occurrences count outside lyrics.
    /// - If a term does not occur and `allowsFuzzy` is set, its fuzzy
    ///   matches: whole words for spaced terms, only the equal characters for
    ///   unspaced terms, so the difference stays visible.
    /// - Separators inside one match are highlighted with it. A range covers
    ///   whole composed characters.
    static func highlight(_ text: String, query: SearchQuery, allowsFuzzy: Bool, inLyrics: Bool) -> HighlightedText {
        guard !text.isEmpty else {
            return HighlightedText(text: text)
        }
        let folded = SearchTextFolder.foldWithSources(text)
        guard !folded.units.isEmpty else {
            return HighlightedText(text: text)
        }
        let unitRanges: [Range<Int>] = folded.units.withUnsafeBufferPointer { units in
            let phraseRanges = occurrences(of: query.phrase, in: units, allowsJoined: !inLyrics)
            if !phraseRanges.isEmpty {
                return phraseRanges
            }
            var ranges: [Range<Int>] = []
            for (index, term) in query.terms.enumerated() {
                let exact = occurrences(of: term, in: units, allowsJoined: !inLyrics)
                if !exact.isEmpty {
                    ranges.append(contentsOf: exact)
                    continue
                }
                guard allowsFuzzy else {
                    continue
                }
                let isLastTerm = index == query.terms.count - 1
                for occurrence in fuzzyOccurrences(of: term, in: units, isLastTerm: isLastTerm, inLyrics: inLyrics) {
                    ranges.append(contentsOf: visibleRanges(of: occurrence, term: term, in: units))
                }
            }
            return ranges
        }
        let sourceRanges = unitRanges
            .filter { !$0.isEmpty }
            .map { folded.sourceRange(of: $0) }
        return HighlightedText(text: text, ranges: merged(sourceRanges))
    }

    /// Ranges sorted, with overlapping and touching ones joined.
    static func merged(_ ranges: [NSRange]) -> [NSRange] {
        let sorted = ranges.sorted { ($0.location, $0.length) < ($1.location, $1.length) }
        var result: [NSRange] = []
        for range in sorted where range.length > 0 {
            if let last = result.last, range.location <= NSMaxRange(last) {
                result[result.count - 1].length = max(NSMaxRange(last), NSMaxRange(range)) - last.location
            } else {
                result.append(range)
            }
        }
        return result
    }
}

private nonisolated extension SearchMatcher {
    /// The units of a fuzzy occurrence to highlight: the whole range for a
    /// spaced term, the runs of units equal to the term for an unspaced one.
    static func visibleRanges(of occurrence: FuzzyOccurrence, term: SearchTerm, in units: Units) -> [Range<Int>] {
        guard term.isUnspaced else {
            return [occurrence.range]
        }
        let equal: [Int] = if term.length == 3 {
            term.joinedUnits.withUnsafeBufferPointer { pattern in
                occurrence.range.enumerated()
                    .filter { offset, position in units[position] == pattern[offset] }
                    .map(\.element)
            }
        } else {
            term.units.withUnsafeBufferPointer { pattern in
                align(pattern, in: units, window: occurrence.range).equal
            }
        }
        // A character outside the BMP is equal only when both of its units
        // are: rare Han characters of one block share their first unit.
        let equalPositions = Set(equal)
        let wholeCharacters = equal.filter { position in
            let unit = units[position]
            if UTF16.isLeadSurrogate(unit) {
                return equalPositions.contains(position + 1)
            }
            if UTF16.isTrailSurrogate(unit) {
                return equalPositions.contains(position - 1)
            }
            return true
        }
        var runs: [Range<Int>] = []
        for position in wholeCharacters {
            if let last = runs.last, last.upperBound == position {
                runs[runs.count - 1] = last.lowerBound ..< position + 1
            } else {
                runs.append(position ..< position + 1)
            }
        }
        return runs
    }
}
