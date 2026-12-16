import Foundation

/// Parses LRC lyrics with a hand-written scanner.
///
/// The output is identical to the Regex parser this replaced, including on
/// malformed files. The patterns it implements, matched on Characters
/// (grapheme clusters) as Swift Regex does:
/// - timestamp `\[(\d+):(\d{1,2})(?:[.:](\d+))?\]`, where `\d` is any
///   Character for which `isNumber` is true (so ０, ٣ and 一 count);
/// - offset tag `\[offset:([+-]?\d+)\]`, anywhere in the file, last one wins;
/// - tag line `^\[.+\]$` and ID tag
///   `(?i)\[(?:ti|ar|al|au|by|re|ve|la|id|tool|length|offset|#)\s*:[^\]]*\]`.
///
/// Lines whose timestamps are plain ASCII next to characters that cannot
/// join a grapheme cluster are scanned as bytes; any other line is scanned as
/// Characters.
nonisolated enum LyricParser {
    static func parse(lrc: String) -> [LyricLine] {
        var source = lrc
        source.makeContiguousUTF8()
        var entries: [(rawTime: TimeInterval, text: String)] = []
        var lastRawTime: TimeInterval?
        var offsetDigits: String?

        source.utf8.withContiguousStorageIfAvailable { bytes in
            forEachLine(in: bytes) { range in
                let scan = scanLine(bytes, range) ?? scanLineAsCharacters(lineString(bytes, range))
                if let lastOffset = scan.offsets.last {
                    offsetDigits = lastOffset
                }
                if scan.timestamps.isEmpty {
                    guard !scan.text.isEmpty, !isTagLine(scan.text), let time = lastRawTime else {
                        return
                    }
                    entries.append((time, scan.text))
                    return
                }
                for timestamp in scan.timestamps {
                    guard let time = timestamp.time else {
                        continue
                    }
                    lastRawTime = time
                    entries.append((time, scan.text))
                }
            }
        }

        let offset = offsetDigits.flatMap { Int($0) }.map { TimeInterval($0) / 1000 } ?? 0
        let sortedLines = entries.enumerated()
            .map { (order: $0.offset, line: LyricLine(time: max(0, $0.element.rawTime - offset), text: $0.element.text)) }
            .sorted {
                if $0.line.time == $1.line.time {
                    return $0.order < $1.order
                }
                return $0.line.time < $1.line.time
            }
            .map(\.line)

        guard let firstLine = sortedLines.first, firstLine.time > 0 else {
            return sortedLines
        }
        return [LyricLine(time: 0, text: "")] + sortedLines
    }

    /// Display lines for lyrics without usable timestamps. LRC ID tags such as
    /// `[ti:]`, `[ar:]` or `[offset:]` are metadata, not lyrics, so they are
    /// dropped; bracketed section markers such as `[Chorus]` are kept.
    static func plainLines(from text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !isIDTagLine($0) }
    }
}

// MARK: - Line results

private nonisolated extension LyricParser {
    struct Timestamp {
        /// Nil when a part does not read as a number (for example ０１).
        let time: TimeInterval?
    }

    struct LineScan {
        var timestamps: [Timestamp] = []
        /// Digits of each offset tag, sign included.
        var offsets: [String] = []
        /// The line without its timestamps, trimmed of whitespace.
        var text = ""
    }

    /// Calls `body` with the byte range of every line. Lines end at the
    /// characters in `CharacterSet.newlines`: U+000A to U+000D, U+0085,
    /// U+2028 and U+2029.
    static func forEachLine(in bytes: UnsafeBufferPointer<UInt8>, _ body: (Range<Int>) -> Void) {
        var start = 0
        var index = 0
        let count = bytes.count
        while index < count {
            let byte = bytes[index]
            var length = 0
            if byte >= 0x0A, byte <= 0x0D {
                length = 1
            } else if byte == 0xC2, index + 1 < count, bytes[index + 1] == 0x85 {
                length = 2
            } else if byte == 0xE2, index + 2 < count, bytes[index + 1] == 0x80,
                      bytes[index + 2] == 0xA8 || bytes[index + 2] == 0xA9
            {
                length = 3
            }
            if length > 0 {
                body(start ..< index)
                index += length
                start = index
            } else {
                index += 1
            }
        }
        body(start ..< count)
    }

    static func lineString(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> String {
        String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self)
    }

    /// `^\[.+\]$`: a bracket at each end and at least one Character between.
    static func isTagLine(_ text: String) -> Bool {
        guard text.first == "[", text.last == "]" else {
            return false
        }
        return !text.dropFirst().dropLast().isEmpty
    }

    /// `(?i)\[(?:ti|ar|al|au|by|re|ve|la|id|tool|length|offset|#)\s*:[^\]]*\]`
    /// against the whole line.
    static func isIDTagLine(_ text: String) -> Bool {
        guard text.utf8.first == UInt8(ascii: "["), text.utf8.last == UInt8(ascii: "]") else {
            return false
        }
        let characters = Array(text)
        guard characters.count >= 3, characters[0] == "[", characters[characters.count - 1] == "]" else {
            return false
        }
        var index = 1
        var matchedKey = false
        for key in idTagKeys {
            guard index + key.count <= characters.count else {
                continue
            }
            var matches = true
            for (offset, expected) in key.enumerated() where !equalsIgnoringASCIICase(characters[index + offset], expected) {
                matches = false
                break
            }
            if matches {
                index += key.count
                matchedKey = true
                break
            }
        }
        guard matchedKey else {
            return false
        }
        while index < characters.count, characters[index].isWhitespace {
            index += 1
        }
        guard index < characters.count, characters[index] == ":" else {
            return false
        }
        index += 1
        // `[^\]]*` up to the closing bracket, which must be the last one.
        while index < characters.count - 1 {
            if characters[index] == "]" {
                return false
            }
            index += 1
        }
        return index == characters.count - 1
    }

    static let idTagKeys: [[UInt8]] = ["ti", "ar", "al", "au", "by", "re", "ve", "la", "id", "tool", "length", "offset", "#"]
        .map { Array($0.utf8) }

    /// A Character equal to `expected` (ASCII) ignoring ASCII case. Swift
    /// Regex case folding matches no other character for these letters.
    static func equalsIgnoringASCIICase(_ character: Character, _ expected: UInt8) -> Bool {
        guard character.unicodeScalars.count == 1, let value = character.asciiValue else {
            return false
        }
        return value == expected || (value | 0x20) == expected && (0x61 ... 0x7A).contains(expected)
    }
}

// MARK: - Byte scanner

private nonisolated extension LyricParser {
    /// Scans one line as bytes, or returns nil when a timestamp or offset
    /// candidate touches a non-ASCII character that could change how Swift
    /// Regex groups the characters (the caller then scans Characters).
    static func scanLine(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> LineScan? {
        var scan = LineScan()
        var removed: [Range<Int>] = []
        var index = range.lowerBound
        let end = range.upperBound
        while index < end {
            guard bytes[index] == UInt8(ascii: "[") else {
                index += 1
                continue
            }
            if index > range.lowerBound, bytes[index - 1] >= 0x80,
               !isClusterBoundaryScalar(scalarBefore(index, in: bytes, lineStart: range.lowerBound))
            {
                return nil
            }
            switch matchTimestamp(bytes, at: index, end: end) {
            case .slow:
                return nil
            case let .matched(matchEnd, timestamp):
                scan.timestamps.append(timestamp)
                removed.append(index ..< matchEnd)
                index = matchEnd
                continue
            case .none:
                break
            }
            switch matchOffset(bytes, at: index, end: end) {
            case .slow:
                return nil
            case let .matched(matchEnd, digits):
                scan.offsets.append(digits)
                index = matchEnd
            case .none:
                index += 1
            }
        }
        scan.text = trimmedText(bytes, line: range, removing: removed)
        return scan
    }

    enum ByteMatch<Value> {
        case none
        case slow
        case matched(end: Int, Value)
    }

    /// `\[(\d+):(\d{1,2})(?:[.:](\d+))?\]` at `start`, which holds `[`.
    static func matchTimestamp(_ bytes: UnsafeBufferPointer<UInt8>, at start: Int, end: Int) -> ByteMatch<Timestamp> {
        guard let minutesEnd = digitRunEnd(bytes, from: start + 1, end: end) else {
            return .slow
        }
        let minutes = start + 1 ..< minutesEnd
        guard !minutes.isEmpty, minutesEnd < end, bytes[minutesEnd] == UInt8(ascii: ":") else {
            return .none
        }
        guard let secondsEnd = digitRunEnd(bytes, from: minutesEnd + 1, end: end) else {
            return .slow
        }
        let seconds = minutesEnd + 1 ..< secondsEnd
        guard (1 ... 2).contains(seconds.count), secondsEnd < end else {
            return .none
        }
        var index = secondsEnd
        var fraction: Range<Int>?
        if bytes[index] == UInt8(ascii: ".") || bytes[index] == UInt8(ascii: ":") {
            guard let fractionEnd = digitRunEnd(bytes, from: index + 1, end: end) else {
                return .slow
            }
            guard fractionEnd > index + 1 else {
                return .none
            }
            fraction = index + 1 ..< fractionEnd
            index = fractionEnd
        }
        guard index < end, bytes[index] == UInt8(ascii: "]") else {
            return .none
        }
        index += 1
        if index < end, bytes[index] >= 0x80, !isClusterBoundaryScalar(scalar(at: index, in: bytes)) {
            return .slow
        }
        let time = parseTime(bytes, minutes: minutes, seconds: seconds, fraction: fraction)
        return .matched(end: index, Timestamp(time: time))
    }

    /// `\[offset:([+-]?\d+)\]` at `start`, which holds `[`.
    static func matchOffset(_ bytes: UnsafeBufferPointer<UInt8>, at start: Int, end: Int) -> ByteMatch<String> {
        var index = start + 1
        for expected in offsetKeyword {
            // A non-ASCII byte here either joins the previous character or
            // starts another one; neither equals the ASCII letter.
            guard index < end, bytes[index] == expected else {
                return .none
            }
            index += 1
        }
        let digitsStart = index
        if index < end, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
            index += 1
        }
        let numberStart = index
        guard let numberEnd = digitRunEnd(bytes, from: numberStart, end: end) else {
            return .slow
        }
        index = numberEnd
        guard index > numberStart, index < end, bytes[index] == UInt8(ascii: "]") else {
            return .none
        }
        let digits = lineString(bytes, digitsStart ..< index)
        index += 1
        if index < end, bytes[index] >= 0x80, !isClusterBoundaryScalar(scalar(at: index, in: bytes)) {
            return .slow
        }
        return .matched(end: index, digits)
    }

    /// The end of the run of ASCII digits from `start`, or nil when the run
    /// stops at a non-ASCII character that might join the previous character
    /// or read as a number (０, ٣, 一), which only the Character scanner can
    /// decide.
    static func digitRunEnd(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, end: Int) -> Int? {
        var index = start
        while index < end, isASCIIDigit(bytes[index]) {
            index += 1
        }
        if index < end, bytes[index] >= 0x80 {
            guard let scalar = scalar(at: index, in: bytes),
                  isClusterBoundaryScalar(scalar),
                  scalar.properties.numericType == nil
            else {
                return nil
            }
        }
        return index
    }

    static let offsetKeyword = Array("offset:".utf8)

    @inline(__always)
    static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    /// The same arithmetic as reading each part with `TimeInterval(_:)`:
    /// whole numbers below 10^15 convert exactly.
    static func parseTime(
        _ bytes: UnsafeBufferPointer<UInt8>,
        minutes: Range<Int>,
        seconds: Range<Int>,
        fraction: Range<Int>?,
    ) -> TimeInterval? {
        let minutesValue = number(bytes, minutes)
        let secondsValue = number(bytes, seconds)
        let fractionalValue: TimeInterval = if let fraction {
            switch fraction.count {
            case 1: number(bytes, fraction) / 10
            case 2: number(bytes, fraction) / 100
            default: number(bytes, fraction.lowerBound ..< fraction.lowerBound + 3) / 1000
            }
        } else {
            0
        }
        return (minutesValue * 60) + secondsValue + fractionalValue
    }

    static func number(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> TimeInterval {
        guard range.count <= 15 else {
            return TimeInterval(lineString(bytes, range)) ?? 0
        }
        var value = 0
        for index in range {
            value = value * 10 + Int(bytes[index] - UInt8(ascii: "0"))
        }
        return TimeInterval(value)
    }

    /// The scalar whose UTF-8 sequence starts at `index`.
    static func scalar(at index: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Unicode.Scalar? {
        var iterator = UnsafeBufferPointer(rebasing: bytes[index...]).makeIterator()
        var decoder = UTF8()
        if case let .scalarValue(scalar) = decoder.decode(&iterator) {
            return scalar
        }
        return nil
    }

    /// The scalar that ends just before `index`.
    static func scalarBefore(_ index: Int, in bytes: UnsafeBufferPointer<UInt8>, lineStart: Int) -> Unicode.Scalar? {
        var start = index - 1
        while start > lineStart, bytes[start] & 0xC0 == 0x80 {
            start -= 1
        }
        return scalar(at: start, in: bytes)
    }

    /// The line without the `removed` ranges, trimmed of the characters in
    /// `CharacterSet.whitespaces` at both ends.
    static func trimmedText(_ bytes: UnsafeBufferPointer<UInt8>, line: Range<Int>, removing removed: [Range<Int>]) -> String {
        var segments: [Range<Int>] = []
        var position = line.lowerBound
        for range in removed {
            if range.lowerBound > position {
                segments.append(position ..< range.lowerBound)
            }
            position = range.upperBound
        }
        if line.upperBound > position {
            segments.append(position ..< line.upperBound)
        }
        // Trim leading whitespace across segments, then trailing.
        while let first = segments.first {
            var start = first.lowerBound
            while start < first.upperBound, let length = whitespaceLength(bytes, at: start, end: first.upperBound) {
                start += length
            }
            if start == first.upperBound {
                segments.removeFirst()
            } else {
                segments[0] = start ..< first.upperBound
                break
            }
        }
        while let last = segments.last {
            var end = last.upperBound
            while end > last.lowerBound, let length = whitespaceLength(bytes, endingAt: end, start: last.lowerBound) {
                end -= length
            }
            if end == last.lowerBound {
                segments.removeLast()
            } else {
                segments[segments.count - 1] = last.lowerBound ..< end
                break
            }
        }
        switch segments.count {
        case 0:
            return ""
        case 1:
            return lineString(bytes, segments[0])
        default:
            var text = ""
            for segment in segments {
                text += lineString(bytes, segment)
            }
            return text
        }
    }

    /// Byte length of the whitespace character starting at `index`, if any.
    static func whitespaceLength(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int, end: Int) -> Int? {
        let byte = bytes[index]
        if byte == 0x09 || byte == 0x20 {
            return 1
        }
        guard byte >= 0xC2, let scalar = scalar(at: index, in: bytes), isTrimmedWhitespace(scalar) else {
            return nil
        }
        let length = UTF8.width(scalar)
        return index + length <= end ? length : nil
    }

    /// Byte length of the whitespace character ending just before `end`, if
    /// any.
    static func whitespaceLength(_ bytes: UnsafeBufferPointer<UInt8>, endingAt end: Int, start: Int) -> Int? {
        let byte = bytes[end - 1]
        if byte == 0x09 || byte == 0x20 {
            return 1
        }
        guard byte >= 0x80 else {
            return nil
        }
        var first = end - 1
        while first > start, bytes[first] & 0xC0 == 0x80 {
            first -= 1
        }
        guard let scalar = scalar(at: first, in: bytes), isTrimmedWhitespace(scalar) else {
            return nil
        }
        return end - first
    }

    /// Membership in `CharacterSet.whitespaces`, which the Regex parser
    /// trimmed with. It is tab plus the Zs category, and on current systems
    /// also U+200B, so it is asked rather than copied.
    static func isTrimmedWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x20:
            true
        case ..<0x80:
            false
        default:
            CharacterSet.whitespaces.contains(scalar)
        }
    }
}

// MARK: - Character scanner

private nonisolated extension LyricParser {
    /// The same patterns on Characters, for lines the byte scanner cannot
    /// decide.
    static func scanLineAsCharacters(_ line: String) -> LineScan {
        let characters = Array(line)
        var scan = LineScan()
        var kept = String.UnicodeScalarView()
        var index = 0
        while index < characters.count {
            if characters[index] == "[" {
                if let (end, timestamp) = matchTimestamp(characters, at: index) {
                    scan.timestamps.append(timestamp)
                    index = end
                    continue
                }
                if let (end, digits) = matchOffset(characters, at: index) {
                    scan.offsets.append(digits)
                    for character in characters[index ..< end] {
                        kept.append(contentsOf: character.unicodeScalars)
                    }
                    index = end
                    continue
                }
            }
            kept.append(contentsOf: characters[index].unicodeScalars)
            index += 1
        }
        scan.text = trimmedScalars(kept)
        return scan
    }

    static func matchTimestamp(_ characters: [Character], at start: Int) -> (Int, Timestamp)? {
        var index = start + 1
        let minutesStart = index
        while index < characters.count, characters[index].isNumber {
            index += 1
        }
        guard index > minutesStart, index < characters.count, characters[index] == ":" else {
            return nil
        }
        let minutes = String(characters[minutesStart ..< index])
        index += 1
        let secondsStart = index
        while index < characters.count, characters[index].isNumber {
            index += 1
        }
        guard (1 ... 2).contains(index - secondsStart), index < characters.count else {
            return nil
        }
        let seconds = String(characters[secondsStart ..< index])
        var fraction = ""
        if characters[index] == "." || characters[index] == ":" {
            let fractionStart = index + 1
            var fractionEnd = fractionStart
            while fractionEnd < characters.count, characters[fractionEnd].isNumber {
                fractionEnd += 1
            }
            guard fractionEnd > fractionStart else {
                return nil
            }
            fraction = String(characters[fractionStart ..< fractionEnd])
            index = fractionEnd
        }
        guard index < characters.count, characters[index] == "]" else {
            return nil
        }
        let time = parseTime(minutes: minutes, seconds: seconds, fraction: fraction)
        return (index + 1, Timestamp(time: time))
    }

    static func matchOffset(_ characters: [Character], at start: Int) -> (Int, String)? {
        var index = start + 1
        for expected in "offset:" {
            guard index < characters.count, characters[index] == expected else {
                return nil
            }
            index += 1
        }
        let digitsStart = index
        if index < characters.count, characters[index] == "+" || characters[index] == "-" {
            index += 1
        }
        let numberStart = index
        while index < characters.count, characters[index].isNumber {
            index += 1
        }
        guard index > numberStart, index < characters.count, characters[index] == "]" else {
            return nil
        }
        return (index + 1, String(characters[digitsStart ..< index]))
    }

    /// Reads each part with `TimeInterval(_:)`, which accepts ASCII digits
    /// only, so a timestamp written with other digits has no time.
    static func parseTime(minutes: String, seconds: String, fraction: String) -> TimeInterval? {
        guard let minutesValue = TimeInterval(minutes),
              let secondsValue = TimeInterval(seconds)
        else {
            return nil
        }
        let fractionalValue: TimeInterval = switch fraction.count {
        case 0:
            0
        case 1:
            TimeInterval(fraction).map { $0 / 10 } ?? 0
        case 2:
            TimeInterval(fraction).map { $0 / 100 } ?? 0
        default:
            TimeInterval(fraction.prefix(3)).map { $0 / 1000 } ?? 0
        }
        return (minutesValue * 60) + secondsValue + fractionalValue
    }

    static func trimmedScalars(_ scalars: String.UnicodeScalarView) -> String {
        var start = scalars.startIndex
        var end = scalars.endIndex
        while start < end, isTrimmedWhitespace(scalars[start]) {
            start = scalars.index(after: start)
        }
        while end > start, isTrimmedWhitespace(scalars[scalars.index(before: end)]) {
            end = scalars.index(before: end)
        }
        return String(scalars[start ..< end])
    }
}

nonisolated extension LyricParser {
    /// Scalars that never join an ASCII character next to them into one
    /// grapheme cluster: no combining marks, joiners, spacing marks,
    /// prepended marks or emoji modifiers. Everything else sends the line to
    /// the Character scanner. `LyricParserParityTests` checks this set
    /// against the platform's cluster rules.
    static func isClusterBoundaryScalar(_ scalar: Unicode.Scalar?) -> Bool {
        guard let value = scalar?.value else {
            return false
        }
        switch value {
        case 0x80 ... 0x2FF, 0x370 ... 0x482, 0x48A ... 0x52F,
             0x2000 ... 0x200B, 0x200E ... 0x206F, 0x2070 ... 0x20CF, 0x2100 ... 0x2BFF,
             0x3000 ... 0x3029, 0x3030 ... 0x3098, 0x309B ... 0x30FF, 0x3100 ... 0x9FFF,
             0xAC00 ... 0xD7A3, 0xFF01 ... 0xFF9D, 0xFFA0 ... 0xFFDC,
             0x1F000 ... 0x1F3FA, 0x1F400 ... 0x1FAFF, 0x20000 ... 0x2FA1F:
            return true
        default:
            return false
        }
    }
}
