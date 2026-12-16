import Foundation

/// The fuzzy tier (SEARCH_DESIGN 3.5).
///
/// - Spaced terms are compared word by word: the first letter must be the
///   same, a swap of neighbours counts as one edit, and the last term may
///   match the beginning of a word. A 4-letter term allows one swap only.
/// - Unspaced terms of 3 characters allow one replaced character, and the
///   match must start and end on a word boundary.
/// - Longer unspaced terms use approximate substring matching (Sellers):
///   insert, delete and replace, found with Myers' bit-parallel scan.
nonisolated extension SearchMatcher {
    /// A near miss of one term: where it lies in the text and how many edits
    /// it needs.
    struct FuzzyOccurrence: Equatable {
        var range: Range<Int>
        var edits: Int
    }

    /// The fewest edits with which `term` matches somewhere in `field`, or
    /// nil when it does not match within its tolerance.
    static func fuzzyEdits(of term: SearchTerm, in field: [UInt16], isLastTerm: Bool, inLyrics: Bool) -> Int? {
        field.withUnsafeBufferPointer { text in
            fuzzyOccurrences(of: term, in: text, isLastTerm: isLastTerm, inLyrics: inLyrics, firstOnly: false)
                .map(\.edits)
                .min()
        }
    }

    /// Fuzzy occurrences of `term` that do not overlap, left to right. For
    /// spaced terms each range covers whole words.
    static func fuzzyOccurrences(
        of term: SearchTerm,
        in text: Units,
        isLastTerm: Bool,
        inLyrics: Bool,
        firstOnly: Bool = false,
    ) -> [FuzzyOccurrence] {
        let tolerance = term.fuzzyTolerance(inLyrics: inLyrics)
        guard tolerance > 0, !text.isEmpty else {
            return []
        }
        if !term.isUnspaced {
            return spacedFuzzyOccurrences(of: term, in: text, isLastTerm: isLastTerm, tolerance: tolerance, firstOnly: firstOnly)
        }
        if term.length == 3 {
            return term.joinedUnits.withUnsafeBufferPointer { pattern in
                replacedCharacterOccurrences(of: pattern, in: text, firstOnly: firstOnly)
            }
        }
        guard term.units.count <= MyersScanner.maximumPatternLength else {
            // A pasted passage: matched exactly only, so that one query
            // cannot cost length × lyrics for every song.
            return []
        }
        return term.units.withUnsafeBufferPointer { pattern in
            approximateOccurrences(of: pattern, in: text, tolerance: tolerance, firstOnly: firstOnly)
        }
    }
}

// MARK: - Spaced terms

nonisolated extension SearchMatcher {
    /// Word ranges: runs of spaced units between separators and script
    /// changes.
    static func spacedWords(in text: Units) -> [Range<Int>] {
        var words: [Range<Int>] = []
        var start: Int?
        for index in 0 ..< text.count {
            if isSpacedWordUnit(text[index]) {
                if start == nil {
                    start = index
                }
            } else if let wordStart = start {
                words.append(wordStart ..< index)
                start = nil
            }
        }
        if let start {
            words.append(start ..< text.count)
        }
        return words
    }

    static func spacedFuzzyOccurrences(
        of term: SearchTerm,
        in text: Units,
        isLastTerm: Bool,
        tolerance: Int,
        firstOnly: Bool,
    ) -> [FuzzyOccurrence] {
        let termWords = term.units.split(separator: SearchCharacterTable.separator).map(Array.init)
        guard let firstWord = termWords.first else {
            return []
        }
        if termWords.count == 1 {
            // One word: compare it with each word of the text as it goes.
            var found: [FuzzyOccurrence] = []
            var index = 0
            let count = text.count
            while index < count {
                guard isSpacedWordUnit(text[index]) else {
                    index += 1
                    continue
                }
                let start = index
                while index < count, isSpacedWordUnit(text[index]) {
                    index += 1
                }
                if let edits = wordEdits(firstWord, text, start ..< index, tolerance: tolerance, allowsPrefix: isLastTerm),
                   edits > 0
                {
                    found.append(FuzzyOccurrence(range: start ..< index, edits: edits))
                    if firstOnly {
                        break
                    }
                }
            }
            return found
        }
        let words = spacedWords(in: text)
        guard words.count >= termWords.count else {
            return []
        }
        var found: [FuzzyOccurrence] = []
        var wordIndex = 0
        while wordIndex + termWords.count <= words.count {
            var edits = 0
            var matched = true
            for (offset, termWord) in termWords.enumerated() {
                let word = words[wordIndex + offset]
                let isLastWord = isLastTerm && offset == termWords.count - 1
                let wordTolerance = SearchTerm(units: termWord).fuzzyTolerance(inLyrics: false)
                guard let wordEdits = wordEdits(termWord, text, word, tolerance: wordTolerance, allowsPrefix: isLastWord) else {
                    matched = false
                    break
                }
                edits += wordEdits
            }
            if matched, edits > 0 {
                let range = words[wordIndex].lowerBound ..< words[wordIndex + termWords.count - 1].upperBound
                found.append(FuzzyOccurrence(range: range, edits: edits))
                if firstOnly {
                    break
                }
                wordIndex += termWords.count
            } else {
                wordIndex += 1
            }
        }
        return found
    }

    @inline(__always)
    static func isSpacedWordUnit(_ unit: UInt16) -> Bool {
        unit != SearchCharacterTable.separator && !SearchCharacterTable.isUnspaced(unit)
    }

    /// Edits between a term word and a text word, or nil when they differ by
    /// more than `tolerance`. Exact equality is not a fuzzy match and returns
    /// 0. With `allowsPrefix`, the term may match the beginning of the word.
    static func wordEdits(_ term: [UInt16], _ text: Units, _ word: Range<Int>, tolerance: Int, allowsPrefix: Bool) -> Int? {
        let termCount = term.count
        let wordCount = word.count
        guard termCount > 0, wordCount > 0, term[0] == text[word.lowerBound] else {
            return nil
        }
        if termCount == 4 {
            // One swap of neighbouring letters only.
            let compared = allowsPrefix ? min(wordCount, 4) : wordCount
            guard compared == 4, allowsPrefix || wordCount == 4 else {
                return nil
            }
            var differences: [Int] = []
            for index in 0 ..< 4 where term[index] != text[word.lowerBound + index] {
                differences.append(index)
            }
            if differences.isEmpty {
                return 0
            }
            guard differences.count == 2, differences[1] == differences[0] + 1,
                  term[differences[0]] == text[word.lowerBound + differences[1]],
                  term[differences[1]] == text[word.lowerBound + differences[0]]
            else {
                return nil
            }
            return 1
        }
        guard abs(termCount - wordCount) <= tolerance || (allowsPrefix && wordCount > termCount) else {
            return nil
        }
        return restrictedEditDistance(term, text, word, limit: tolerance, allowsPrefix: allowsPrefix)
    }

    /// Optimal string alignment distance (insert, delete, replace, swap of
    /// neighbours), or nil above `limit`. With `allowsPrefix`, the smallest
    /// distance to any prefix of the word.
    static func restrictedEditDistance(_ term: [UInt16], _ text: Units, _ word: Range<Int>, limit: Int, allowsPrefix: Bool) -> Int? {
        let rows = term.count
        let columns = word.count
        let width = columns + 1
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: width * 3) { buffer in
            var previousPrevious = UnsafeMutableBufferPointer(rebasing: buffer[0 ..< width])
            var previous = UnsafeMutableBufferPointer(rebasing: buffer[width ..< width * 2])
            var current = UnsafeMutableBufferPointer(rebasing: buffer[width * 2 ..< width * 3])
            for column in 0 ... columns {
                previous[column] = column
                previousPrevious[column] = 0
            }
            for row in 1 ... rows {
                current[0] = row
                var rowMinimum = row
                let termUnit = term[row - 1]
                for column in 1 ... columns {
                    let textUnit = text[word.lowerBound + column - 1]
                    let cost = termUnit == textUnit ? 0 : 1
                    var value = min(previous[column - 1] + cost, previous[column] + 1, current[column - 1] + 1)
                    if row > 1, column > 1, termUnit == text[word.lowerBound + column - 2], term[row - 2] == textUnit {
                        value = min(value, previousPrevious[column - 2] + 1)
                    }
                    current[column] = value
                    rowMinimum = min(rowMinimum, value)
                }
                if rowMinimum > limit {
                    return nil
                }
                swap(&previousPrevious, &previous)
                swap(&previous, &current)
            }
            var distance = previous[columns]
            if allowsPrefix {
                for column in 1 ... columns {
                    distance = min(distance, previous[column])
                }
            }
            return distance <= limit ? distance : nil
        }
    }
}

// MARK: - Unspaced terms

nonisolated extension SearchMatcher {
    /// Three-character windows that start and end on a word boundary and
    /// differ from `pattern` in exactly one character.
    static func replacedCharacterOccurrences(of pattern: Units, in text: Units, firstOnly: Bool) -> [FuzzyOccurrence] {
        guard pattern.count == 3, text.count >= 3 else {
            return []
        }
        var found: [FuzzyOccurrence] = []
        var start = 0
        while start + 3 <= text.count {
            defer { start += 1 }
            guard isWordStart(text, start), isWordEnd(text, start + 3) else {
                continue
            }
            var differences = 0
            for offset in 0 ..< 3 {
                let unit = text[start + offset]
                if unit == SearchCharacterTable.separator {
                    differences = 2
                    break
                }
                if unit != pattern[offset] {
                    differences += 1
                }
            }
            if differences == 1 {
                found.append(FuzzyOccurrence(range: start ..< start + 3, edits: 1))
                if firstOnly {
                    break
                }
                start += 2
            }
        }
        return found
    }

    /// Approximate occurrences with at most `tolerance` edits that do not
    /// overlap, each at a local minimum of the edit count.
    static func approximateOccurrences(of pattern: Units, in text: Units, tolerance: Int, firstOnly: Bool) -> [FuzzyOccurrence] {
        let ends = approximateEnds(of: pattern, in: text, tolerance: tolerance)
        var found: [FuzzyOccurrence] = []
        var index = 0
        var lastEnd = 0
        while index < ends.count {
            // Within a run of neighbouring ends, take the one with the fewest
            // edits.
            var best = ends[index]
            var next = index + 1
            while next < ends.count, ends[next].end == ends[next - 1].end + 1 {
                if ends[next].edits < best.edits {
                    best = ends[next]
                }
                next += 1
            }
            index = next
            guard best.edits > 0, best.end >= lastEnd else {
                continue
            }
            let windowStart = max(lastEnd, best.end - pattern.count - tolerance)
            let alignment = align(pattern, in: text, window: windowStart ..< best.end)
            guard alignment.edits <= tolerance, alignment.start < best.end else {
                continue
            }
            found.append(FuzzyOccurrence(range: alignment.start ..< best.end, edits: alignment.edits))
            lastEnd = best.end
            if firstOnly {
                break
            }
        }
        return found
    }

    /// Ends (exclusive) of substrings within `tolerance` edits of `pattern`
    /// (at most 64 units), with their edit counts, in text order.
    static func approximateEnds(of pattern: Units, in text: Units, tolerance: Int) -> [(end: Int, edits: Int)] {
        MyersScanner(pattern: pattern).ends(in: text, tolerance: tolerance)
    }

    /// Sellers alignment of `pattern` to a substring of `text` that ends at
    /// `window.upperBound`: its start, its edit count, and the text
    /// positions whose units equal the pattern unit they align with.
    static func align(_ pattern: Units, in text: Units, window: Range<Int>) -> (start: Int, edits: Int, equal: [Int]) {
        let rows = pattern.count
        let columns = window.count
        let width = columns + 1
        var table = [Int](repeating: 0, count: (rows + 1) * width)
        for row in 0 ... rows {
            table[row * width] = row
        }
        if rows > 0, columns > 0 {
            for row in 1 ... rows {
                for column in 1 ... columns {
                    let cost = pattern[row - 1] == text[window.lowerBound + column - 1] ? 0 : 1
                    table[row * width + column] = min(
                        table[(row - 1) * width + column - 1] + cost,
                        table[(row - 1) * width + column] + 1,
                        table[row * width + column - 1] + 1,
                    )
                }
            }
        }
        var row = rows
        var column = columns
        var equal: [Int] = []
        while row > 0, column > 0 {
            let value = table[row * width + column]
            let diagonal = table[(row - 1) * width + column - 1]
            let isEqual = pattern[row - 1] == text[window.lowerBound + column - 1]
            if isEqual, value == diagonal {
                equal.append(window.lowerBound + column - 1)
                row -= 1
                column -= 1
            } else if !isEqual, value == diagonal + 1 {
                row -= 1
                column -= 1
            } else if value == table[(row - 1) * width + column] + 1 {
                row -= 1
            } else {
                column -= 1
            }
        }
        return (window.lowerBound + column, table[rows * width + columns], equal.reversed())
    }
}

/// Myers' bit-parallel approximate string matching for patterns of up to 64
/// units: for every text position, the fewest edits of the pattern against a
/// substring ending there.
nonisolated struct MyersScanner {
    /// Bits in the scanner's state words.
    static let maximumPatternLength = 64
    private static let slotCount = 128
    private let count: Int
    /// Open addressing by unit: the unit plus one (0 marks an empty slot)
    /// and the bit mask of its positions in the pattern.
    private var slots: [(key: UInt32, mask: UInt64)]

    init(pattern: SearchMatcher.Units) {
        count = pattern.count
        slots = Array(repeating: (0, 0), count: Self.slotCount)
        // 64 units at most, so the 128 slots never fill and probing ends.
        for (index, unit) in pattern.prefix(Self.maximumPatternLength).enumerated() {
            let key = UInt32(unit) + 1
            var slot = Int(unit) & (Self.slotCount - 1)
            while slots[slot].key != 0, slots[slot].key != key {
                slot = (slot + 1) & (Self.slotCount - 1)
            }
            slots[slot].key = key
            slots[slot].mask |= 1 << UInt64(index)
        }
    }

    func ends(in text: SearchMatcher.Units, tolerance: Int) -> [(end: Int, edits: Int)] {
        guard count > 0, count <= Self.maximumPatternLength else {
            return []
        }
        return slots.withUnsafeBufferPointer { slots in
            let highBit: UInt64 = 1 << UInt64(count - 1)
            var positive: UInt64 = ~0
            var negative: UInt64 = 0
            var score = count
            var ends: [(end: Int, edits: Int)] = []
            for position in 0 ..< text.count {
                let unit = text[position]
                let key = UInt32(unit) + 1
                var slot = Int(unit) & (Self.slotCount - 1)
                var equal: UInt64 = 0
                while slots[slot].key != 0 {
                    if slots[slot].key == key {
                        equal = slots[slot].mask
                        break
                    }
                    slot = (slot + 1) & (Self.slotCount - 1)
                }
                let verticalX = equal | negative
                let horizontalX = (((equal & positive) &+ positive) ^ positive) | equal
                var horizontalPositive = negative | ~(horizontalX | positive)
                var horizontalNegative = positive & horizontalX
                if horizontalPositive & highBit != 0 {
                    score += 1
                } else if horizontalNegative & highBit != 0 {
                    score -= 1
                }
                horizontalPositive <<= 1
                horizontalNegative <<= 1
                positive = horizontalNegative | ~(verticalX | horizontalPositive)
                negative = horizontalPositive & verticalX
                if score <= tolerance {
                    ends.append((position + 1, score))
                }
            }
            return ends
        }
    }
}
