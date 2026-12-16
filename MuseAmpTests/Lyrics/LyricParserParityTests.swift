import Foundation
@testable import MuseAmp
import Testing

/// Pure functions, off the main actor so a long property run never holds
/// up the main-actor suites running beside it.
nonisolated struct LyricParserParityTests {
    @Test
    func `the scanner agrees with the regex parser on generated files`() {
        var generator = SeededGenerator(seed: 0x1EC0)
        var failures: [String] = []
        for iteration in 0 ..< 4000 {
            let lrc = iteration % 3 == 0
                ? LyricParityInput.structured(using: &generator)
                : LyricParityInput.malformed(using: &generator)
            if let difference = LyricParityInput.difference(lrc) {
                failures.append(difference)
            }
        }
        #expect(failures.isEmpty, "\(failures.count) differences, first: \(failures.prefix(3))")
    }

    @Test(arguments: [
        "",
        "[00:12.34]Hello\n[00:10]World",
        "[ti:Title]\n[ar:Artist]\n[offset:+500]\n[00:01.00]One\n[00:02.00]Two",
        "[offset:-250]\n[00:00.10]Clamped",
        "[01:08.00][03:20.00][03:50.00]Chorus\n[02:10.00]Verse",
        "[00:01.00]One\ncontinued\n[Chorus]\n[00:02.00]Two",
        "[00:01.1234567]Long fraction\n[00:02:03]Colon\n[1:2]Short",
        "[000000000000000000001:01]Leading zeros\n[99999999999999999999:00]Huge",
        "[00:1\u{301}2]Accent inside\n[00:12]\u{301}Mark after\n\u{0600}[00:12]Prepended",
        "[００:１２]Full width\n[٠٠:١٢]Arabic\n[一:二]Han\n[00:12.٣]Mixed",
        "[00:12]Trailing zero width\u{200B}\n[00:13]\u{3000}Ideographic space\u{3000}",
        "[00:01]A\r\n[00:02]B\r[00:03]C\u{2028}[00:04]D\u{2029}[00:05]E\u{85}[00:06]F",
        "[00:01]👨‍👩‍👧 family\n[00:02]🇺🇸[00:03]flag",
        "[[00:01]]Brackets\n[00:01.5.6]Two dots\n[00:123]Long seconds\n[00:1.]Empty fraction",
        "  [00:01]Indented\n\t[00:02] Tab\nEnd time[00:03]\n[00:04]a [00:05] b\n让风[00:06.10]吹走[00:06.40]",
        "a[00:01]\u{301}Mark after inline\na\u{0600}[00:02]Prepended inline\n我[00:03]你\n[00:04]a[0١:05]b\n[00:06]a[00:7]b",
    ])
    func `the scanner agrees with the regex parser on known edge cases`(lrc: String) {
        #expect(LyricParityInput.difference(lrc) == nil)
    }

    /// The byte scanner hands a line to the patterns when a scalar after a
    /// bracket may join it; every scalar the platform joins to `]` must be
    /// flagged.
    @Test
    func `every scalar that joins a bracket is flagged`() {
        var missed: [String] = []
        for value in UInt32(0x80) ... 0x10FFFF {
            if let scalar = Unicode.Scalar(value), !LyricParser.joinsPrevious(scalar), ("]" + String(scalar)).count == 1 {
                missed.append(String(value, radix: 16))
            }
        }
        #expect(missed.isEmpty, "\(missed.prefix(20))")
    }

    /// The scanner splits lines and trims text with the same character sets
    /// as `components(separatedBy: .newlines)` and
    /// `trimmingCharacters(in: .whitespaces)`; this pins those sets.
    @Test
    func `line breaks and trimmed whitespace match foundation`() {
        let newlines: [UInt32] = [0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029]
        for value in UInt32(0) ... 0x3000 {
            guard let scalar = Unicode.Scalar(value) else {
                continue
            }
            #expect(CharacterSet.newlines.contains(scalar) == newlines.contains(value), "U+\(String(value, radix: 16))")
            let lrc = "[00:01]a\(String(scalar))b\n[00:02]\(String(scalar))c\(String(scalar))"
            #expect(LyricParityInput.difference(lrc) == nil, "U+\(String(value, radix: 16))")
        }
    }

    /// Timestamps at the start of each line, word timestamps inside the
    /// lines, and indented lines all stay on the byte path.
    @Test(arguments: [
        "[%1$02d:%2$02d.%3$02d]让风吹走所有的忧伤 I will carry your lantern home %3$d",
        "[%1$02d:%2$02d.10]让风[%1$02d:%2$02d.40]吹走[%1$02d:%2$02d.70]所有的忧伤",
        "  [%1$02d:%2$02d.%3$02d] I will carry your lantern home",
    ])
    func `the scanner is faster than the regex parser`(line: String) {
        let file = (0 ..< 60).map { String(format: line, $0 / 60, $0 % 60, $0) }.joined(separator: "\n")
        let clock = ContinuousClock()
        var count = 0
        let scanner = clock.measure {
            for _ in 0 ..< 50 {
                count += LyricParser.parse(lrc: file).count
            }
        }
        let regex = clock.measure {
            for _ in 0 ..< 50 {
                count += RegexLyricParser.parse(lrc: file).count
            }
        }
        print("LyricParser, 60-line file: scanner \(scanner / 50), regex \(regex / 50)")
        let lines = LyricParser.parse(lrc: file).count
        #expect(lines >= 60 && count == 2 * 50 * lines)
        #expect(scanner * 2 < regex)
    }
}

/// Inputs for the parity tests and the comparison itself.
nonisolated enum LyricParityInput {
    static let pieces: [String] = [
        "[", "]", ":", ".", "0", "1", "2", "5", "9", "00", "01", "59", "123", "[00:", "[01:02", ".34]", ":5]",
        "[offset:", "+", "-", "500", "[offset:-250]", "[offset:+1000]", "[OFFSET:5]",
        "[ti:", "[ar:", "[al:", "[Ti :x]", "[by:]", "[#:", "[tool:", "[length: 3:00]", "[re:", "[ve:", "[la:", "[id:", "[au:",
        " ", "  ", "\t", "\u{3000}", "\u{00A0}", "\u{2003}", "\u{202F}", "\u{205F}", "\u{1680}", "\u{200B}",
        "\n", "\r\n", "\r", "\u{2028}", "\u{2029}", "\u{85}", "\u{0B}", "\u{0C}",
        "a", "Hello", "World", "café", "e\u{301}", "\u{301}", "\u{20E3}", "\u{FE0F}", "\u{200D}", "\u{1F3FB}",
        "\u{0600}", "\u{0903}", "\u{0E33}",
        "我", "爱", "你", "让风吹走所有的忧伤", "一", "二", "三", "十", "〇", "０", "１", "５", "٣", "²", "½", "Ⅻ", "١٢",
        "👨‍👩‍👧", "🇺🇸", "❤️", "♪", "「", "」", "（", "）", "【", "】", "ｶﾞ", "\u{FF9E}", "\u{3099}", "가", "\u{1100}\u{1161}",
        "[Chorus]", "[副歌]", "[]", "[]]", "[[", "]]", "[00:00.00]", "[00:12.34]", "[1:2]", "[00:01:02]", "[99:59.999]",
        "[00:01.5.6]", "[00:123]", "[00:1.]", "[000000000000000000001:01]", "[1:01.1234567]", "[00:1\u{301}2]",
        "[0\u{301}0:12]", "[00:12]\u{301}", "\u{0600}[00:12]", "[００:１２]", "[٠٠:١٢]", "[一:二]", "[00:12.٣]",
    ]

    /// Pieces of timestamps, tags, separators and awkward scalars in any
    /// order, plus random scalars.
    static func malformed(using generator: inout SeededGenerator) -> String {
        var text = ""
        for _ in 0 ..< Int.random(in: 0 ... 40, using: &generator) {
            if Int.random(in: 0 ..< 4, using: &generator) == 0 {
                text += SearchTestText.randomScalar(using: &generator)
            } else {
                text += pieces[Int.random(in: 0 ..< pieces.count, using: &generator)]
            }
        }
        return text
    }

    /// Files shaped like real LRC: tags, an offset, lines with zero to three
    /// timestamps in the usual formats.
    static func structured(using generator: inout SeededGenerator) -> String {
        var lines: [String] = []
        if Bool.random(using: &generator) {
            lines.append("[ti:Song \(Int.random(in: 0 ... 9, using: &generator))]")
        }
        if Bool.random(using: &generator) {
            lines.append("[offset:\(Int.random(in: -3000 ... 3000, using: &generator))]")
        }
        let words = ["让风吹走", "所有的忧伤", "I will carry", "your lantern home", "  ", "♪", "（副歌）", "Café", "e\u{301}", ""]
        for _ in 0 ..< Int.random(in: 0 ... 30, using: &generator) {
            var line = ""
            for _ in 0 ..< Int.random(in: 0 ... 3, using: &generator) {
                let minutes = Int.random(in: 0 ... 12, using: &generator)
                let seconds = Int.random(in: 0 ... 59, using: &generator)
                switch Int.random(in: 0 ... 3, using: &generator) {
                case 0:
                    line += String(format: "[%02d:%02d]", minutes, seconds)
                case 1:
                    line += String(format: "[%02d:%02d.%02d]", minutes, seconds, Int.random(in: 0 ... 99, using: &generator))
                case 2:
                    line += String(format: "[%d:%d.%03d]", minutes, seconds, Int.random(in: 0 ... 999, using: &generator))
                default:
                    line += String(format: "[%02d:%02d:%02d]", minutes, seconds, Int.random(in: 0 ... 99, using: &generator))
                }
            }
            for _ in 0 ..< Int.random(in: 0 ... 3, using: &generator) {
                line += words[Int.random(in: 0 ..< words.count, using: &generator)]
            }
            lines.append(line)
        }
        let separators = ["\n", "\r\n", "\r", "\u{2028}"]
        return lines.joined(separator: separators[Int.random(in: 0 ..< separators.count, using: &generator)])
    }

    /// Nil when both parsers give the same lines (times compared bit for bit,
    /// text scalar for scalar) and the same plain lines.
    static func difference(_ lrc: String) -> String? {
        let expected = RegexLyricParser.parse(lrc: lrc)
        let actual = LyricParser.parse(lrc: lrc)
        let sameLines = expected.count == actual.count && zip(expected, actual).allSatisfy {
            $0.time.bitPattern == $1.time.bitPattern && Array($0.text.unicodeScalars) == Array($1.text.unicodeScalars)
        }
        if !sameLines {
            return "parse \(lrc.debugDescription): regex \(expected), scanner \(actual)"
        }
        let expectedPlain = RegexLyricParser.plainLines(from: lrc).map { Array($0.unicodeScalars) }
        let actualPlain = LyricParser.plainLines(from: lrc).map { Array($0.unicodeScalars) }
        if expectedPlain != actualPlain {
            return "plain lines \(lrc.debugDescription)"
        }
        return nil
    }
}

/// The Regex parser as it was before the scanner (e31c6d2), kept as the
/// oracle the scanner must agree with.
nonisolated enum RegexLyricParser {
    static func parse(lrc: String) -> [LyricLine] {
        let offset = parseOffset(from: lrc)
        var parsedLines: [(order: Int, line: LyricLine)] = []
        var lastAdjustedTime: TimeInterval?

        for rawLine in lrc.components(separatedBy: .newlines) {
            let timestamps = rawLine.matches(of: timestampPattern)

            if timestamps.isEmpty {
                let text = rawLine.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty,
                      text.wholeMatch(of: tagLinePattern) == nil,
                      let time = lastAdjustedTime
                else {
                    continue
                }
                parsedLines.append((
                    order: parsedLines.count,
                    line: LyricLine(time: time, text: text),
                ))
                continue
            }

            let text = rawLine
                .replacing(timestampPattern, with: "")
                .trimmingCharacters(in: .whitespaces)

            for timestamp in timestamps {
                guard let time = parseTime(
                    minutes: String(timestamp.output.1),
                    seconds: String(timestamp.output.2),
                    fraction: String(timestamp.output.3 ?? ""),
                ) else {
                    continue
                }

                let adjustedTime = max(0, time - offset)
                lastAdjustedTime = adjustedTime
                parsedLines.append((
                    order: parsedLines.count,
                    line: LyricLine(time: adjustedTime, text: text),
                ))
            }
        }

        let sortedLines = splitMultilineEntries(
            parsedLines
                .sorted {
                    if $0.line.time == $1.line.time {
                        return $0.order < $1.order
                    }
                    return $0.line.time < $1.line.time
                }
                .map(\.line),
        )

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
            .filter { !$0.isEmpty && $0.wholeMatch(of: idTagLinePattern) == nil }
    }
}

private nonisolated extension RegexLyricParser {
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

    static var tagLinePattern: Regex<Substring> {
        #/^\[.+\]$/#
    }

    static func splitMultilineEntries(_ lines: [LyricLine]) -> [LyricLine] {
        lines.flatMap { line -> [LyricLine] in
            let parts = line.text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard parts.count > 1 else { return [line] }
            return parts.map { LyricLine(time: line.time, text: $0) }
        }
    }

    /// LRC `[offset:]` is in milliseconds; a positive value shifts lyrics
    /// earlier (display time = tag time - offset). The last tag wins.
    static func parseOffset(from lrc: String) -> TimeInterval {
        guard let match = lrc.matches(of: offsetPattern).last,
              let value = Int(match.output.1)
        else {
            return 0
        }
        return TimeInterval(value) / 1000
    }

    static func parseTime(
        minutes: String,
        seconds: String,
        fraction: String,
    ) -> TimeInterval? {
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
}
