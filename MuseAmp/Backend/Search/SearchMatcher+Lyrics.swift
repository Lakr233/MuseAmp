import Foundation

/// How a query matched lyrics, best last (SEARCH_DESIGN 3.6).
nonisolated enum LyricsMatchKind: Comparable, Sendable {
    /// Some terms matched the lyrics, the others the title, artist or album.
    case termsWithMetadata
    case termsInTwoLines
    case termsInLine
    case phraseAcrossLines
    case phraseInLine
}

/// One place where a query matches lyrics.
nonisolated struct SearchLyricsMatch: SearchMatchRanking, Equatable {
    /// 2 to 0, SEARCH_DESIGN 3.6.
    let band: Int
    let kind: LyricsMatchKind
    /// The lines the match covers, as indices into the folded lines.
    let lines: ClosedRange<Int>
    /// The first matched unit starts its line.
    let isAtLineStart: Bool
    let edits: Int
    /// Folded position of the first matched unit; orders matches in a song.
    let position: Int

    /// Band, then phrase in one line, phrase across lines, terms in one
    /// line, terms in two lines, terms partly in metadata; then a match at
    /// the start of a line, then fewer edits.
    static func ranks(_ lhs: Self, before rhs: Self) -> Bool? {
        if lhs.band != rhs.band {
            return lhs.band > rhs.band
        }
        if lhs.kind != rhs.kind {
            return lhs.kind > rhs.kind
        }
        if lhs.isAtLineStart != rhs.isAtLineStart {
            return lhs.isAtLineStart
        }
        return lhs.edits == rhs.edits ? nil : lhs.edits < rhs.edits
    }

    /// Orders matches inside one song: by rank, then earlier first.
    static func isBetter(_ lhs: Self, than rhs: Self) -> Bool {
        ranks(lhs, before: rhs) ?? (lhs.position < rhs.position)
    }
}

/// Lyrics matching (SEARCH_DESIGN 3.4): the whole phrase may run across line
/// breaks; otherwise all terms must fall within one line or two adjacent
/// lines, and terms that are not in the lyrics may match the song's title,
/// artist or album. At least one term must match the lyrics. Joined matches
/// are not used.
nonisolated extension SearchMatcher {
    /// The best match of `query` in `lyrics`, or nil.
    static func matchLyrics(
        _ lyrics: FoldedLines,
        metadata: [SearchFieldText],
        query: SearchQuery,
        tier: SearchMatchTier,
    ) -> SearchLyricsMatch? {
        var best: SearchLyricsMatch?
        for match in lyricsMatches(lyrics, metadata: metadata, query: query, tier: tier) {
            if best.map({ SearchLyricsMatch.isBetter(match, than: $0) }) ?? true {
                best = match
            }
        }
        return best
    }

    /// Every match of `query` in `lyrics`, in text order. Phrase matches are
    /// listed per occurrence; term matches per line window.
    static func lyricsMatches(
        _ lyrics: FoldedLines,
        metadata: [SearchFieldText],
        query: SearchQuery,
        tier: SearchMatchTier,
    ) -> [SearchLyricsMatch] {
        guard query.searchesLyrics, !lyrics.units.isEmpty, !lyrics.lineStarts.isEmpty else {
            return []
        }
        return lyrics.units.withUnsafeBufferPointer { text in
            let phraseMatches = phraseMatches(in: lyrics, text: text, query: query, tier: tier)
            if !phraseMatches.isEmpty || query.terms.count == 1 {
                return phraseMatches
            }
            return termMatches(in: lyrics, text: text, metadata: metadata, query: query, tier: tier)
        }
    }
}

private nonisolated extension SearchMatcher {
    struct TermOccurrence {
        var range: Range<Int>
        var edits: Int
    }

    static func phraseMatches(
        in lyrics: FoldedLines,
        text: Units,
        query: SearchQuery,
        tier: SearchMatchTier,
    ) -> [SearchLyricsMatch] {
        var occurrences = occurrences(of: query.phrase, in: text, allowsJoined: false)
            .map { TermOccurrence(range: $0, edits: 0) }
        if occurrences.isEmpty, tier == .fuzzy, query.terms.count == 1 {
            occurrences = fuzzyOccurrences(of: query.phrase, in: text, isLastTerm: true, inLyrics: true)
                .map { TermOccurrence(range: $0.range, edits: $0.edits) }
        }
        return occurrences.map { occurrence in
            let firstLine = lyrics.line(containing: occurrence.range.lowerBound)
            let lastLine = lyrics.line(containing: occurrence.range.upperBound - 1)
            let isExact = occurrence.edits == 0
            let band = isExact ? (query.looksLikeLyrics ? 2 : 1) : 0
            return SearchLyricsMatch(
                band: band,
                kind: firstLine == lastLine ? .phraseInLine : .phraseAcrossLines,
                lines: firstLine ... lastLine,
                isAtLineStart: Int(lyrics.lineStarts[firstLine]) == occurrence.range.lowerBound,
                edits: occurrence.edits,
                position: occurrence.range.lowerBound,
            )
        }
    }

    static func termMatches(
        in lyrics: FoldedLines,
        text: Units,
        metadata: [SearchFieldText],
        query: SearchQuery,
        tier: SearchMatchTier,
    ) -> [SearchLyricsMatch] {
        let terms = query.terms
        let allowedMissing = tier == .fuzzy ? query.allowedMissingTerms : 0
        var occurrencesByTerm: [[TermOccurrence]] = []
        occurrencesByTerm.reserveCapacity(terms.count)
        // Edits each term needs to match the title, artist or album; nil
        // when it does not. Only asked for terms that are not in the lyrics,
        // which is all that a window can use them for.
        var metadataEdits: [Int?] = []
        metadataEdits.reserveCapacity(terms.count)
        var termsInLyrics = 0
        var unmatchable = 0
        for (index, term) in terms.enumerated() {
            let isLastTerm = index == terms.count - 1
            var found = occurrences(of: term, in: text, allowsJoined: false)
                .map { TermOccurrence(range: $0, edits: 0) }
            if found.isEmpty, tier == .fuzzy {
                found = fuzzyOccurrences(of: term, in: text, isLastTerm: isLastTerm, inLyrics: true)
                    .map { TermOccurrence(range: $0.range, edits: $0.edits) }
            }
            let edits = Self.metadataEdits(of: term, in: metadata, tier: tier, isLastTerm: isLastTerm)
            if found.isEmpty {
                if edits == nil {
                    unmatchable += 1
                    if unmatchable > allowedMissing {
                        return [] // stop before scanning the remaining terms
                    }
                }
            } else {
                termsInLyrics += 1
            }
            occurrencesByTerm.append(found)
            metadataEdits.append(edits)
        }
        guard termsInLyrics > 0 else {
            return []
        }

        var windows = TermWindows(lyrics: lyrics, termCount: terms.count)
        for (term, occurrences) in occurrencesByTerm.enumerated() {
            for occurrence in occurrences {
                windows.add(occurrence, term: term)
            }
        }
        return windows.matches(metadataEdits: metadataEdits, allowedMissing: allowedMissing)
    }

    static func metadataEdits(of term: SearchTerm, in metadata: [SearchFieldText], tier: SearchMatchTier, isLastTerm: Bool) -> Int? {
        if metadata.contains(where: { bestQuality(of: term, in: $0.units) != nil }) {
            return 0
        }
        guard tier == .fuzzy else {
            return nil
        }
        return metadata.compactMap { fuzzyEdits(of: term, in: $0.units, isLastTerm: isLastTerm, inLyrics: false) }.min()
    }

    /// Term occurrences bucketed by line, to find the windows of one line or
    /// two adjacent lines that hold the terms.
    struct TermWindows {
        let lyrics: FoldedLines
        let termCount: Int
        /// The next line with text after each line, or -1.
        private var nextLine: [Int]
        /// Fewest edits per line and term for occurrences inside the line,
        /// or -1.
        private var inLine: [Int]
        /// Fewest edits per line and term for occurrences that run from the
        /// line into the next line with text, or -1.
        private var crossing: [Int]
        private var firstInLine: [Int]
        private var firstCrossing: [Int]

        init(lyrics: FoldedLines, termCount: Int) {
            self.lyrics = lyrics
            self.termCount = termCount
            let lineCount = lyrics.lineStarts.count
            var nextLine = [Int](repeating: -1, count: lineCount)
            var following = -1
            for line in stride(from: lineCount - 1, through: 0, by: -1) {
                nextLine[line] = following
                if !lyrics.range(ofLine: line).isEmpty {
                    following = line
                }
            }
            self.nextLine = nextLine
            inLine = [Int](repeating: -1, count: lineCount * termCount)
            crossing = inLine
            firstInLine = [Int](repeating: .max, count: lineCount)
            firstCrossing = firstInLine
        }

        mutating func add(_ occurrence: TermOccurrence, term: Int) {
            let firstLine = lyrics.line(containing: occurrence.range.lowerBound)
            let lastLine = lyrics.line(containing: occurrence.range.upperBound - 1)
            let slot = firstLine * termCount + term
            if firstLine == lastLine {
                inLine[slot] = inLine[slot] < 0 ? occurrence.edits : min(inLine[slot], occurrence.edits)
                firstInLine[firstLine] = min(firstInLine[firstLine], occurrence.range.lowerBound)
            } else if lastLine == nextLine[firstLine] {
                crossing[slot] = crossing[slot] < 0 ? occurrence.edits : min(crossing[slot], occurrence.edits)
                firstCrossing[firstLine] = min(firstCrossing[firstLine], occurrence.range.lowerBound)
            }
        }

        func matches(metadataEdits: [Int?], allowedMissing: Int) -> [SearchLyricsMatch] {
            var matches: [SearchLyricsMatch] = []
            for line in 0 ..< lyrics.lineStarts.count {
                let startsHere = min(firstInLine[line], firstCrossing[line])
                guard startsHere != .max else {
                    continue
                }
                let single = firstInLine[line] == .max ? nil : match(
                    lines: line ... line,
                    metadataEdits: metadataEdits,
                    allowedMissing: allowedMissing,
                    first: firstInLine[line],
                ) { inLine[line * termCount + $0] }
                if let single, single.kind == .termsInLine {
                    matches.append(single)
                    continue
                }
                var pair: SearchLyricsMatch?
                let next = nextLine[line]
                if next >= 0 {
                    pair = match(
                        lines: line ... next,
                        metadataEdits: metadataEdits,
                        allowedMissing: allowedMissing,
                        first: startsHere,
                    ) { term in
                        [inLine[line * termCount + term], crossing[line * termCount + term], inLine[next * termCount + term]]
                            .filter { $0 >= 0 }
                            .min() ?? -1
                    }
                }
                if let pair, pair.kind == .termsInTwoLines {
                    matches.append(pair)
                } else if let found = single ?? pair {
                    matches.append(found)
                }
            }
            return matches
        }

        /// The match for one window, given the fewest edits of each term
        /// inside it (-1 when absent).
        private func match(
            lines: ClosedRange<Int>,
            metadataEdits: [Int?],
            allowedMissing: Int,
            first: Int,
            editsInWindow: (Int) -> Int,
        ) -> SearchLyricsMatch? {
            var inWindow = 0
            var edits = 0
            var missing = 0
            for term in 0 ..< termCount {
                let termEdits = editsInWindow(term)
                if termEdits >= 0 {
                    inWindow += 1
                    edits += termEdits
                } else if let fromMetadata = metadataEdits[term] {
                    edits += fromMetadata
                } else {
                    missing += 1
                }
            }
            guard inWindow > 0, missing <= allowedMissing else {
                return nil
            }
            edits += missing * SearchMatcher.missingTermPenalty
            let kind: LyricsMatchKind = if inWindow == termCount {
                lines.count > 1 ? .termsInTwoLines : .termsInLine
            } else {
                .termsWithMetadata
            }
            return SearchLyricsMatch(
                band: edits > 0 ? 0 : 1,
                kind: kind,
                lines: lines,
                isAtLineStart: first == Int(lyrics.lineStarts[lines.lowerBound]),
                edits: edits,
                position: first,
            )
        }
    }
}
