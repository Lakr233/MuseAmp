import Foundation

/// Text in its folded form, the one form every comparison uses.
nonisolated struct FoldedText: Sendable, Equatable {
    /// Folded UTF-16 units.
    var units: [UInt16] = []
    /// For each folded unit, the UTF-16 offset in the source where its
    /// composed character starts. Empty when folded without sources.
    var sources: [Int] = []
    /// For each folded unit, the UTF-16 offset in the source where its
    /// composed character ends. Empty when folded without sources.
    var ends: [Int] = []

    /// The source range covered by the folded units in `range`: from the
    /// start of the first unit's composed character to the end of the last
    /// one's, so it never splits an emoji, a ligature or an accented letter.
    func sourceRange(of range: Range<Int>) -> NSRange {
        let start = sources[range.lowerBound]
        return NSRange(location: start, length: ends[range.upperBound - 1] - start)
    }
}

/// Lyric lines folded into one run of units, in the order given (timeline
/// order for synced lyrics), so that a phrase can match across a line break.
nonisolated struct FoldedLines: Sendable, Equatable {
    var units: [UInt16] = []
    /// For each line, the index of its first folded unit. An empty line
    /// starts where the next line starts. The separator kept between two
    /// lines of spaced text belongs to neither.
    var lineStarts: [Int32] = []

    /// The line that contains the folded unit at `position`.
    func line(containing position: Int) -> Int {
        var lower = 0
        var upper = lineStarts.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if Int(lineStarts[middle]) <= position {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return max(0, lower - 1)
    }

    /// The folded units of `line`, without the separator that follows it.
    func range(ofLine line: Int) -> Range<Int> {
        let start = Int(lineStarts[line])
        var end = line + 1 < lineStarts.count ? Int(lineStarts[line + 1]) : units.count
        if end > start, units[end - 1] == SearchCharacterTable.separator {
            end -= 1
        }
        return start ..< max(start, end)
    }
}

/// Folds text for search (SEARCH_DESIGN 3.1): Traditional to Simplified
/// Chinese, case, diacritics, width, compatibility forms and Hiragana to
/// Katakana; apostrophes and invisible characters removed; whitespace and
/// punctuation reduced to one separator, which is dropped at either end and
/// next to scripts written without spaces.
nonisolated enum SearchTextFolder {
    /// Folded units only, as the index stores them.
    static func fold(_ text: String) -> [UInt16] {
        var folder = Folder(tracksSources: false)
        folder.append(text)
        return folder.output.units
    }

    /// Folded units with the source range of each, for highlighting.
    static func foldWithSources(_ text: String) -> FoldedText {
        var folder = Folder(tracksSources: true)
        folder.append(text)
        return folder.output
    }

    /// Folds lines into one run. A line break acts as a separator.
    static func foldLines(_ lines: [String]) -> FoldedLines {
        var folder = Folder(tracksSources: false)
        var lineStarts: [Int32] = []
        lineStarts.reserveCapacity(lines.count)
        var linesWaitingForStart = 0
        for line in lines {
            folder.breakWord()
            linesWaitingForStart += 1
            if let firstUnit = folder.append(line) {
                // Lines that produced nothing start where this one starts.
                lineStarts.append(contentsOf: repeatElement(Int32(firstUnit), count: linesWaitingForStart))
                linesWaitingForStart = 0
            }
        }
        let end = Int32(folder.output.units.count)
        lineStarts.append(contentsOf: repeatElement(end, count: linesWaitingForStart))
        return FoldedLines(units: folder.output.units, lineStarts: lineStarts)
    }
}

private nonisolated struct Folder {
    let tracksSources: Bool
    var output = FoldedText()
    /// Source range of the first separator waiting to be written, if any.
    private var pendingSeparator: Range<Int>?
    /// Offset of the current string within everything appended so far.
    private var baseOffset = 0
    private var buffer: [UInt16] = []

    init(tracksSources: Bool) {
        self.tracksSources = tracksSources
    }

    /// Ends the current word, as a line break would.
    mutating func breakWord() {
        if pendingSeparator == nil {
            pendingSeparator = baseOffset ..< baseOffset
        }
    }

    /// Folds `text` onto the output. Returns the index of the first unit
    /// that belongs to `text`, after any separator written before it, or nil
    /// when `text` added no units.
    @discardableResult
    mutating func append(_ text: String) -> Int? {
        buffer.removeAll(keepingCapacity: true)
        buffer.append(contentsOf: text.utf16)
        let input = buffer // shares storage; the loop below never writes it
        var firstUnit: Int?
        SearchCharacterTable.values.withUnsafeBufferPointer { table in
            input.withUnsafeBufferPointer { input in
                let count = input.count
                var index = 0
                while index < count {
                    let value = table[Int(input[index])]
                    let nextIsComplex = index + 1 < count && table[Int(input[index + 1])] == SearchCharacterTable.complex
                    if value == SearchCharacterTable.complex || nextIsComplex {
                        let end = clusterEnd(from: index)
                        foldCluster(from: index, to: end, table: table, firstUnit: &firstUnit)
                        index = end
                    } else if value == SearchCharacterTable.drop {
                        index += 1
                    } else if value == SearchCharacterTable.separator {
                        if pendingSeparator == nil {
                            pendingSeparator = baseOffset + index ..< baseOffset + index + 1
                        }
                        index += 1
                    } else {
                        emit(value, source: index, end: index + 1)
                        if firstUnit == nil {
                            firstUnit = output.units.count - 1
                        }
                        index += 1
                    }
                }
            }
        }
        baseOffset += input.count
        return firstUnit
    }

    /// The end of the composed character that starts at `start`, using the
    /// platform's grapheme cluster rules (which also join half-width voicing
    /// marks to the kana before them).
    private func clusterEnd(from start: Int) -> Int {
        let count = buffer.count
        var window = 16
        while true {
            var upper = min(count, start + window)
            if upper < count, UTF16.isLeadSurrogate(buffer[upper - 1]) {
                upper += 1 // a split pair would decode as U+FFFD and end the cluster early
            }
            let text = String(decoding: buffer[start ..< upper], as: UTF16.self)
            let length = text.first.map(\.utf16.count) ?? 1
            if length < upper - start || upper == count {
                return start + max(1, min(length, upper - start))
            }
            window *= 2
        }
    }

    private mutating func foldCluster(
        from start: Int,
        to end: Int,
        table: UnsafeBufferPointer<UInt16>,
        firstUnit: inout Int?,
    ) {
        let cluster = String(decoding: buffer[start ..< end], as: UTF16.self)
        let folded = SearchCharacterTable.baseFold(cluster)
        for scalar in folded.unicodeScalars {
            if SearchCharacterTable.isInvisible(scalar) {
                continue
            }
            guard scalar.value <= 0xFFFF else {
                // A Simplified form of a BMP Traditional character folds to
                // that character, as the Traditional one does.
                if let unit = SearchCharacterTable.supplementaryFolds[scalar.value] {
                    emit(unit, source: start, end: end)
                    firstUnit = firstUnit ?? output.units.count - 1
                    continue
                }
                // Outside the BMP: emoji and other rare Han characters stay
                // as they are.
                guard !SearchCharacterTable.joinsNeighbour(scalar) else {
                    continue
                }
                for unit in String(scalar).utf16 {
                    emit(unit, source: start, end: end)
                }
                firstUnit = firstUnit ?? output.units.count - 2
                continue
            }
            let unit = UInt16(scalar.value)
            let value = table[Int(unit)]
            switch value {
            case SearchCharacterTable.drop:
                continue
            case SearchCharacterTable.separator:
                if pendingSeparator == nil {
                    pendingSeparator = baseOffset + start ..< baseOffset + end
                }
            case SearchCharacterTable.complex:
                // Conjoining jamo that composition left apart become
                // compatibility jamo, which never compose with what follows.
                // Anything else that joins a neighbour (a mark that folding
                // kept) is dropped: written on its own, it would join a
                // different neighbour when the text is folded again.
                guard let jamo = SearchCharacterTable.compatibilityJamo[unit] else {
                    continue
                }
                emit(jamo, source: start, end: end)
                firstUnit = firstUnit ?? output.units.count - 1
            default:
                emit(value, source: start, end: end)
                firstUnit = firstUnit ?? output.units.count - 1
            }
        }
    }

    private mutating func emit(_ unit: UInt16, source: Int, end: Int) {
        if let pending = pendingSeparator {
            pendingSeparator = nil
            if let last = output.units.last,
               !SearchCharacterTable.isUnspaced(last),
               !SearchCharacterTable.isUnspaced(unit)
            {
                output.units.append(SearchCharacterTable.separator)
                if tracksSources {
                    output.sources.append(pending.lowerBound)
                    output.ends.append(pending.upperBound)
                }
            }
        }
        output.units.append(unit)
        if tracksSources {
            output.sources.append(baseOffset + source)
            output.ends.append(baseOffset + end)
        }
    }
}
