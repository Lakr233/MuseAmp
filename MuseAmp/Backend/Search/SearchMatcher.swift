import Foundation

/// How well a term matches a field, best last (SEARCH_DESIGN 3.3).
nonisolated enum SearchMatchQuality: Comparable, Sendable {
    /// Matched in the fuzzy tier only.
    case fuzzy
    /// Matched with the separators of the field ignored: "acdc" in "AC/DC".
    case joined
    case contains
    /// At the start of a word other than the first.
    case wordStart
    case prefix
    /// The whole field.
    case exact
}

/// What a field is to the entity it belongs to, for ranking.
nonisolated enum SearchFieldRole: Sendable {
    /// Song or album title, artist or playlist name.
    case name
    /// The artist of a song, the album artist of an album.
    case artist
    /// The album of a song, and its album artist.
    case album
    /// Title or artist of a song inside a playlist.
    case secondary
}

/// One folded field of an entity.
nonisolated struct SearchFieldText: Sendable, Equatable {
    let role: SearchFieldRole
    let units: [UInt16]
}

nonisolated extension SearchFieldText {
    init(role: SearchFieldRole, text: String) {
        self.init(role: role, units: SearchTextFolder.fold(text))
    }
}

nonisolated enum SearchMatchTier: Sendable {
    /// Exact, prefix, word start, contains and joined matches.
    case exact
    /// The exact tier plus near misses (SEARCH_DESIGN 3.5). Terms that match
    /// exactly stay exact.
    case fuzzy
}

/// A match that ranks against others of its kind (SEARCH_DESIGN 3.6).
nonisolated protocol SearchMatchRanking: Sendable {
    /// Higher ranks first; 0 is the fuzzy tier.
    var band: Int { get }
    /// Whether `lhs` ranks first; nil on a tie.
    static func ranks(_ lhs: Self, before rhs: Self) -> Bool?
}

/// The result of matching a song, album, artist or playlist by its fields.
nonisolated struct SearchMetadataMatch: SearchMatchRanking, Equatable {
    /// 3 to 0, SEARCH_DESIGN 3.6.
    let band: Int
    /// The phrase's quality on the name when it occurs there, otherwise the
    /// weakest term's quality.
    let quality: SearchMatchQuality
    /// Edits over all fuzzy terms, plus a penalty for each missing term.
    let edits: Int
    /// Share of the name that the match covers, 0 to 1.
    let coverage: Double

    var isFuzzy: Bool {
        band == 0
    }

    /// Band, quality, fewer edits, share of the field covered.
    static func ranks(_ lhs: Self, before rhs: Self) -> Bool? {
        if lhs.band != rhs.band {
            return lhs.band > rhs.band
        }
        if lhs.quality != rhs.quality {
            return lhs.quality > rhs.quality
        }
        if lhs.edits != rhs.edits {
            return lhs.edits < rhs.edits
        }
        return lhs.coverage == rhs.coverage ? nil : lhs.coverage > rhs.coverage
    }
}

/// Matching and highlighting on folded text (SEARCH_DESIGN 3.3 to 3.7).
nonisolated enum SearchMatcher {
    /// Edits counted for a term that the fuzzy tier allows to be missing.
    static let missingTermPenalty = 3

    /// Matches an entity: every term must match at least one field;
    /// different terms may match different fields.
    static func matchMetadata(
        _ fields: [SearchFieldText],
        query: SearchQuery,
        tier: SearchMatchTier,
    ) -> SearchMetadataMatch? {
        let nameUnits = fields.first(where: { $0.role == .name })?.units ?? []
        var weakest = SearchMatchQuality.exact
        var allPrimary = true
        var coveredInName = 0
        var edits = 0
        var missing = 0
        var usedFuzzy = false

        for (termIndex, term) in query.terms.enumerated() {
            var best: SearchMatchQuality?
            var inPrimary = false
            var nameQuality: SearchMatchQuality?
            for field in fields {
                guard let quality = bestQuality(of: term, in: field.units) else {
                    continue
                }
                best = max(best ?? quality, quality)
                if field.role == .name || field.role == .artist {
                    inPrimary = true
                }
                if field.role == .name {
                    nameQuality = max(nameQuality ?? quality, quality)
                }
            }
            if let best {
                weakest = min(weakest, best)
                allPrimary = allPrimary && inPrimary
                if nameQuality != nil {
                    coveredInName += term.length
                }
                continue
            }
            guard tier == .fuzzy else {
                return nil
            }
            let isLastTerm = termIndex == query.terms.count - 1
            var fewestEdits: Int?
            for field in fields {
                guard let found = fuzzyEdits(of: term, in: field.units, isLastTerm: isLastTerm, inLyrics: false) else {
                    continue
                }
                fewestEdits = min(fewestEdits ?? found, found)
                if field.role == .name {
                    coveredInName += term.length
                }
            }
            if let fewestEdits {
                usedFuzzy = true
                edits += fewestEdits
            } else {
                missing += 1
            }
        }

        if missing > 0 {
            guard missing <= query.allowedMissingTerms, missing < query.terms.count else {
                return nil
            }
            usedFuzzy = true
            edits += missing * missingTermPenalty
        }

        let nameLength = nameUnits.count(where: { $0 != SearchCharacterTable.separator })
        let phraseQuality = bestQuality(of: query.phrase, in: nameUnits)
        let covered = phraseQuality != nil ? query.phrase.length : coveredInName
        let coverage = nameLength == 0 ? 0 : min(1, Double(covered) / Double(nameLength))

        if usedFuzzy {
            return SearchMetadataMatch(band: 0, quality: .fuzzy, edits: edits, coverage: coverage)
        }
        let band = if let phraseQuality, phraseQuality >= .prefix {
            3
        } else if allPrimary {
            2
        } else {
            1
        }
        return SearchMetadataMatch(
            band: band,
            quality: phraseQuality ?? weakest,
            edits: 0,
            coverage: coverage,
        )
    }

    /// The best exact-tier quality of `term` in `field`, or nil.
    static func bestQuality(of term: SearchTerm, in field: [UInt16]) -> SearchMatchQuality? {
        field.withUnsafeBufferPointer { text in
            term.units.withUnsafeBufferPointer { pattern in
                var best: SearchMatchQuality?
                var position = 0
                while let found = nextOccurrence(of: pattern, in: text, from: position) {
                    let quality = occurrenceQuality(at: found, length: pattern.count, in: text)
                    if !term.isShort || quality >= .wordStart {
                        best = max(best ?? quality, quality)
                        if quality >= .wordStart {
                            break // later occurrences cannot be better
                        }
                    }
                    position = found + 1
                }
                if best == nil, term.length >= 3,
                   term.joinedUnits.withUnsafeBufferPointer({ nextJoinedOccurrence(of: $0, in: text, from: 0) }) != nil
                {
                    best = .joined
                }
                return best
            }
        }
    }
}

// MARK: - Primitives on folded units

nonisolated extension SearchMatcher {
    typealias Units = UnsafeBufferPointer<UInt16>

    /// The start of the text, the unit after a separator, or a change
    /// between spaced and unspaced script ("夜曲live" starts a word at "live").
    @inline(__always)
    static func isWordStart(_ text: Units, _ position: Int) -> Bool {
        guard position > 0 else {
            return true
        }
        let previous = text[position - 1]
        if previous == SearchCharacterTable.separator {
            return true
        }
        guard position < text.count else {
            return false
        }
        return SearchCharacterTable.isUnspaced(previous) != SearchCharacterTable.isUnspaced(text[position])
    }

    /// The end of the text, the unit before a separator, or a change between
    /// spaced and unspaced script.
    @inline(__always)
    static func isWordEnd(_ text: Units, _ position: Int) -> Bool {
        guard position < text.count, position > 0 else {
            return true
        }
        let next = text[position]
        if next == SearchCharacterTable.separator {
            return true
        }
        return SearchCharacterTable.isUnspaced(text[position - 1]) != SearchCharacterTable.isUnspaced(next)
    }

    static func occurrenceQuality(at position: Int, length: Int, in text: Units) -> SearchMatchQuality {
        if position == 0 {
            return length == text.count ? .exact : .prefix
        }
        return isWordStart(text, position) ? .wordStart : .contains
    }

    /// The first position at or after `start` where `pattern` occurs.
    static func nextOccurrence(of pattern: Units, in text: Units, from start: Int) -> Int? {
        let patternCount = pattern.count
        guard patternCount > 0, text.count >= patternCount else {
            return nil
        }
        let first = pattern[0]
        let last = text.count - patternCount
        var position = start
        while position <= last {
            if text[position] == first {
                var offset = 1
                while offset < patternCount, text[position + offset] == pattern[offset] {
                    offset += 1
                }
                if offset == patternCount {
                    return position
                }
            }
            position += 1
        }
        return nil
    }

    /// The first occurrence at or after `start` of `pattern` (no separators)
    /// in `text` with its separators ignored, starting and ending on word
    /// boundaries. Returns the range in `text`.
    static func nextJoinedOccurrence(of pattern: Units, in text: Units, from start: Int) -> Range<Int>? {
        guard pattern.count >= 3 else {
            return nil
        }
        let first = pattern[0]
        var position = start
        while position < text.count {
            defer { position += 1 }
            guard text[position] == first, isWordStart(text, position) else {
                continue
            }
            var index = position
            var matched = 0
            while matched < pattern.count, index < text.count {
                let unit = text[index]
                if unit == SearchCharacterTable.separator {
                    index += 1
                    continue
                }
                guard unit == pattern[matched] else {
                    break
                }
                matched += 1
                index += 1
            }
            if matched == pattern.count, isWordEnd(text, index) {
                return position ..< index
            }
        }
        return nil
    }

    /// Every occurrence of `term`, as ranges in `text`: exact occurrences
    /// (only at word starts for short terms), or joined ones when there are
    /// none and `allowsJoined` is set.
    static func occurrences(of term: SearchTerm, in text: Units, allowsJoined: Bool) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        term.units.withUnsafeBufferPointer { pattern in
            var position = 0
            while let found = nextOccurrence(of: pattern, in: text, from: position) {
                if !term.isShort || isWordStart(text, found) {
                    ranges.append(found ..< found + pattern.count)
                }
                position = found + 1
            }
        }
        guard ranges.isEmpty, allowsJoined, term.length >= 3 else {
            return ranges
        }
        term.joinedUnits.withUnsafeBufferPointer { pattern in
            var position = 0
            while let found = nextJoinedOccurrence(of: pattern, in: text, from: position) {
                ranges.append(found)
                position = found.upperBound
            }
        }
        return ranges
    }
}
