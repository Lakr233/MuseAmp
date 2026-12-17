import Foundation

/// Parses LRC lyrics with these patterns, matched on Characters (grapheme
/// clusters) as Swift Regex does:
/// - timestamp `\[(\d+):(\d{1,2})(?:[.:](\d+))?\]`;
/// - offset tag `\[offset:([+-]?\d+)\]`, anywhere in the file, last one wins;
/// - tag line `^\[.+\]$` and ID tag
///   `(?i)\[(?:ti|ar|al|au|by|re|ve|la|id|tool|length|offset|#)\s*:[^\]]*\]`.
///
/// Lines whose timestamps and offset tags are ASCII, wherever they are, and
/// whose other brackets cannot begin either are scanned as bytes, which gives
/// the same result about 200 times faster; any other line goes to the
/// patterns. `LyricParserParityTests` compares both with the old parser.
nonisolated enum LyricParser {
    static func parse(lrc: String) -> [LyricLine] {
        var source = lrc
        source.makeContiguousUTF8()
        var entries: [(rawTime: TimeInterval, text: String)] = []
        var lastRawTime: TimeInterval?
        var offsetDigits: String?

        source.utf8.withContiguousStorageIfAvailable { bytes in
            forEachLine(in: bytes) { range in
                let scan = scanLine(bytes, range)
                    ?? matchLine(String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self))
                if let lastOffset = scan.offsets.last {
                    offsetDigits = lastOffset
                }
                if scan.times.isEmpty {
                    guard !scan.text.isEmpty, !isTagLine(scan.text), let time = lastRawTime else {
                        return
                    }
                    entries.append((time, scan.text))
                    return
                }
                for case let time? in scan.times {
                    lastRawTime = time
                    entries.append((time, scan.text))
                }
            }
        }

        // LRC `[offset:]` is in milliseconds; a positive value shifts lyrics
        // earlier. The last tag wins.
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
            .filter { line in
                guard !line.isEmpty else {
                    return false
                }
                // The pattern runs only on lines that could match it.
                let utf8 = line.utf8
                return utf8.first != UInt8(ascii: "[") || utf8.last != UInt8(ascii: "]") || !utf8.contains(UInt8(ascii: ":"))
                    || line.wholeMatch(of: idTagLinePattern) == nil
            }
    }
}

private nonisolated extension LyricParser {
    /// `[mm:ss]`, `[mm:ss.x…]` or `[mm:ss:xx]`. Fractions longer than
    /// milliseconds are accepted and truncated by `parseTime`.
    static var timestampPattern: Regex<(Substring, Substring, Substring, Substring?)> {
        #/\[(\d+):(\d{1,2})(?:[.:](\d+))?\]/#
    }

    static var idTagLinePattern: Regex<Substring> {
        #/(?i)\[(?:ti|ar|al|au|by|re|ve|la|id|tool|length|offset|#)\s*:[^\]]*\]/#
    }

    static var offsetPattern: Regex<(Substring, Substring)> {
        #/\[offset:([+-]?\d+)\]/#
    }

    struct LineScan {
        /// One per timestamp; nil when a part does not read as a number.
        var times: [TimeInterval?] = []
        /// Digits of each offset tag, sign included.
        var offsets: [String] = []
        /// The line without its timestamps, trimmed of whitespace.
        var text = ""
    }

    /// One line through the patterns.
    static func matchLine(_ line: String) -> LineScan {
        let timestamps = line.matches(of: timestampPattern)
        return LineScan(
            times: timestamps.map { match in
                parseTime(minutes: String(match.output.1), seconds: String(match.output.2), fraction: String(match.output.3 ?? ""))
            },
            offsets: line.matches(of: offsetPattern).map { String($0.output.1) },
            text: (timestamps.isEmpty ? line : line.replacing(timestampPattern, with: "")).trimmingCharacters(in: .whitespaces),
        )
    }

    /// `^\[.+\]$`: a bracket at each end and at least one Character between.
    static func isTagLine(_ text: String) -> Bool {
        text.first == "[" && text.last == "]" && !text.dropFirst().dropLast().isEmpty
    }

    static func parseTime(minutes: String, seconds: String, fraction: String) -> TimeInterval? {
        guard let minutesValue = TimeInterval(minutes), let secondsValue = TimeInterval(seconds) else {
            return nil
        }
        let fractionalValue: TimeInterval = switch fraction.count {
        case 0: 0
        case 1: TimeInterval(fraction).map { $0 / 10 } ?? 0
        case 2: TimeInterval(fraction).map { $0 / 100 } ?? 0
        default: TimeInterval(fraction.prefix(3)).map { $0 / 1000 } ?? 0
        }
        return (minutesValue * 60) + secondsValue + fractionalValue
    }
}

// MARK: - Byte scanner

private nonisolated extension LyricParser {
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

    /// The patterns on a line whose timestamps and offset tags are ASCII
    /// and whose other brackets cannot begin either; nil for any other line.
    /// A scalar that could join a matched bracket into a larger Character
    /// also gives nil.
    static func scanLine(_ bytes: UnsafeBufferPointer<UInt8>, _ line: Range<Int>) -> LineScan? {
        var scan = LineScan()
        var text = ""
        var kept = line.lowerBound
        var index = line.lowerBound
        while let bracket = bytes[index ..< line.upperBound].firstIndex(of: UInt8(ascii: "[")) {
            index = bracket + 1
            guard index < line.upperBound else {
                break
            }
            let keyword = "offset:".utf8
            if bytes[index ..< line.upperBound].starts(with: keyword) {
                guard startsCharacter(bytes, at: bracket, lineStart: line.lowerBound),
                      let (end, digits) = offset(bytes, from: index + keyword.count, end: line.upperBound)
                else {
                    return nil
                }
                scan.offsets.append(digits)
                index = end
            } else if isDigit(bytes[index]) {
                // Timestamps anywhere in the line, as in word-timed lyrics.
                guard startsCharacter(bytes, at: bracket, lineStart: line.lowerBound),
                      let (end, time) = timestamp(bytes, from: index, end: line.upperBound),
                      !joinsPrevious(bytes, at: end, end: line.upperBound)
                else {
                    return nil
                }
                scan.times.append(time)
                text += String(decoding: UnsafeBufferPointer(rebasing: bytes[kept ..< bracket]), as: UTF8.self)
                kept = end
                index = end
            } else if bytes[index] >= 0x80 {
                return nil
            }
        }
        text += String(decoding: UnsafeBufferPointer(rebasing: bytes[kept ..< line.upperBound]), as: UTF8.self)
        scan.text = text.trimmingCharacters(in: .whitespaces)
        return scan
    }

    /// Whether the `[` at `index` begins a Character: only a prepended scalar
    /// (U+0600 and the like) before it joins it, so the platform is asked
    /// about the scalar before it.
    static func startsCharacter(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int, lineStart: Int) -> Bool {
        guard index > lineStart, bytes[index - 1] >= 0x80 else {
            return true
        }
        var start = index - 1
        while start > lineStart, bytes[start] & 0xC0 == 0x80 {
            start -= 1
        }
        return (String(decoding: UnsafeBufferPointer(rebasing: bytes[start ..< index]), as: UTF8.self) + "[").count == 2
    }

    /// `[+-]?\d+]` in ASCII from `start`: the index after the `]` and the
    /// digits with their sign.
    static func offset(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, end: Int) -> (Int, String)? {
        var index = start
        if index < end, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
            index += 1
        }
        let close = digitsEnd(bytes, from: index, end: end)
        guard close > index, close < end, bytes[close] == UInt8(ascii: "]"), !joinsPrevious(bytes, at: close + 1, end: end) else {
            return nil
        }
        return (close + 1, String(decoding: UnsafeBufferPointer(rebasing: bytes[start ..< close]), as: UTF8.self))
    }

    /// `(\d+):(\d{1,2})(?:[.:](\d+))?]` in ASCII from `start`: the index
    /// after the `]` and the time.
    static func timestamp(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, end: Int) -> (Int, TimeInterval)? {
        let minutesEnd = digitsEnd(bytes, from: start, end: end)
        guard minutesEnd > start, minutesEnd < end, bytes[minutesEnd] == UInt8(ascii: ":") else {
            return nil
        }
        let secondsEnd = digitsEnd(bytes, from: minutesEnd + 1, end: end)
        guard (1 ... 2).contains(secondsEnd - minutesEnd - 1), secondsEnd < end else {
            return nil
        }
        var close = secondsEnd
        var fraction: TimeInterval = 0
        if bytes[close] == UInt8(ascii: ".") || bytes[close] == UInt8(ascii: ":") {
            close = digitsEnd(bytes, from: secondsEnd + 1, end: end)
            let digits = min(close - secondsEnd - 1, 3)
            guard digits > 0 else {
                return nil
            }
            fraction = number(bytes, secondsEnd + 1 ..< secondsEnd + 1 + digits) / [10, 100, 1000][digits - 1]
        }
        guard close < end, bytes[close] == UInt8(ascii: "]") else {
            return nil
        }
        return (close + 1, number(bytes, start ..< minutesEnd) * 60 + number(bytes, minutesEnd + 1 ..< secondsEnd) + fraction)
    }

    static func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    static func digitsEnd(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int, end: Int) -> Int {
        var index = start
        while index < end, isDigit(bytes[index]) {
            index += 1
        }
        return index
    }

    /// The same value as `TimeInterval(_:)` on the digits: whole numbers
    /// below 10^15 convert exactly.
    static func number(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> TimeInterval {
        guard range.count <= 15 else {
            return TimeInterval(String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self)) ?? 0
        }
        var value = 0
        for index in range {
            value = value * 10 + Int(bytes[index] - UInt8(ascii: "0"))
        }
        return TimeInterval(value)
    }

    /// Whether the scalar starting at `index` may join the one before it.
    static func joinsPrevious(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int, end: Int) -> Bool {
        guard index < end, bytes[index] >= 0x80 else {
            return false
        }
        var iterator = UnsafeBufferPointer(rebasing: bytes[index ..< end]).makeIterator()
        var decoder = UTF8()
        guard case let .scalarValue(scalar) = decoder.decode(&iterator) else {
            return true
        }
        return joinsPrevious(scalar)
    }
}

nonisolated extension LyricParser {
    /// Whether `scalar` may join the character before it into one grapheme
    /// cluster: marks, format characters, emoji modifiers and the two vowels
    /// that are spacing marks. `LyricParserParityTests` checks that every
    /// scalar the platform joins to `]` is among them.
    static func joinsPrevious(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .spacingMark, .format:
            true
        default:
            scalar.properties.isGraphemeExtend || scalar.properties.isEmojiModifier
                || scalar.value == 0x0E33 || scalar.value == 0x0EB3
        }
    }
}
