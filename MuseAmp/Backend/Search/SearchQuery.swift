import Foundation

/// One search query, folded once (SEARCH_DESIGN 3.2).
nonisolated struct SearchQuery: Hashable, Sendable {
    /// Trimmed, as typed.
    let text: String
    /// Identity for history and caching: "周杰倫" and "周杰伦" share one key.
    let foldedKey: String
    /// The whole query, folded.
    let phrase: SearchTerm
    /// The query split on whitespace, each part folded, without duplicates,
    /// at most ``maximumTermCount``.
    let terms: [SearchTerm]

    static let maximumTermCount = 8

    /// Nil when nothing is left after folding, for example a query of
    /// punctuation only.
    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let phraseUnits = SearchTextFolder.fold(trimmed)
        guard !phraseUnits.isEmpty else {
            return nil
        }
        var terms: [SearchTerm] = []
        var seen: Set<[UInt16]> = []
        for part in trimmed.split(whereSeparator: \.isWhitespace) {
            let units = SearchTextFolder.fold(String(part))
            guard !units.isEmpty, seen.insert(units).inserted else {
                continue
            }
            terms.append(SearchTerm(units: units))
            if terms.count == Self.maximumTermCount {
                break
            }
        }
        self.text = trimmed
        foldedKey = String(decoding: phraseUnits, as: UTF16.self)
        phrase = SearchTerm(units: phraseUnits)
        self.terms = terms.isEmpty ? [phrase] : terms
    }

    /// Lyrics are searched from 2 Chinese, Japanese or Korean characters or
    /// 3 letters (SEARCH_DESIGN 3.5).
    var searchesLyrics: Bool {
        phrase.isUnspaced ? phrase.length >= 2 : phrase.length >= 3
    }

    /// 5 or more unspaced characters, or 3 or more terms: a lyrics phrase
    /// match then ranks with matches on names (SEARCH_DESIGN 3.6).
    var looksLikeLyrics: Bool {
        phrase.unspacedCount >= 5 || terms.count >= 3
    }

    /// Whether `title` is the query itself: equal once both are folded, so
    /// case, width, Chinese script and punctuation at either end do not count.
    func isExactTitle(_ title: String) -> Bool {
        SearchTextFolder.fold(title) == phrase.units
    }

    /// In the fuzzy tier, a query with 4 or more spaced terms may miss one
    /// term, and with 7 or more, two.
    var allowedMissingTerms: Int {
        let spacedCount = terms.count(where: { !$0.isUnspaced })
        if spacedCount >= 7 {
            return 2
        }
        return spacedCount >= 4 ? 1 : 0
    }
}

/// A folded query term.
nonisolated struct SearchTerm: Hashable, Sendable {
    /// Folded units. A term typed with punctuation inside ("AC/DC") keeps
    /// one separator there.
    let units: [UInt16]
    /// ``units`` without separators.
    let joinedUnits: [UInt16]
    /// Contains Han, kana, Hangul or another script written without spaces
    /// (``SearchCharacterTable/isUnspaced(_:)``).
    let isUnspaced: Bool
    /// Units of scripts written without spaces.
    let unspacedCount: Int

    init(units: [UInt16]) {
        self.units = units
        joinedUnits = units.filter { $0 != SearchCharacterTable.separator }
        unspacedCount = units.count(where: SearchCharacterTable.isUnspaced)
        isUnspaced = unspacedCount > 0
    }

    /// Folded units without separators.
    var length: Int {
        joinedUnits.count
    }

    /// 1 or 2 letters or digits: matches only at the start of a word.
    var isShort: Bool {
        !isUnspaced && length <= 2
    }

    /// Edits allowed in the fuzzy tier (SEARCH_DESIGN 3.5). Unspaced terms of
    /// 3 characters allow one replaced character in metadata only; see
    /// ``SearchMatcher``.
    func fuzzyTolerance(inLyrics: Bool) -> Int {
        if isUnspaced {
            switch length {
            case ..<3: return 0
            case 3: return inLyrics ? 0 : 1
            case 4: return inLyrics ? 0 : 1
            case 5 ... 7: return 1
            case 8 ... 11: return 2
            default: return 3
            }
        }
        switch length {
        case ..<4: return 0
        case 4: return 1 // one swap of neighbouring letters only
        case 5 ... 8: return 1
        default: return 2
        }
    }
}
