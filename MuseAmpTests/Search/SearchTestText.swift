import Foundation

/// SplitMix64: the same sequence on every run, so a failing case can be
/// reproduced from its seed.
nonisolated struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// Random text for the property tests: pieces that stress folding (scripts
/// written with and without spaces, emoji sequences, ligatures, decomposed
/// and stacked accents, half-width kana, conjoining jamo, invisible
/// characters) mixed with random scalars from the whole code space.
nonisolated enum SearchTestText {
    static let pieces: [String] = [
        "a", "B", "Love", " ", "  ", "-", "/", "&", "'", "\u{2019}", "!", ".", "\n", "\t", "\u{3000}",
        "café", "e\u{301}", "E\u{301}\u{302}", "\u{301}", "ß", "ﬁ", "ﬂ", "ﬀ", "Ǆ", "İ", "Σ", "ς", "Ω",
        "我", "愛", "妳", "臺灣", "後來", "沈", "乾", "看過來", "ｶﾞ", "ｶ", "\u{FF9E}", "が", "ガ", "カ\u{3099}", "ゟ",
        "가", "\u{1100}\u{1161}\u{11A8}", "ㄱ", "ﾥ",
        "👨‍👩‍👧", "👍🏽", "🇺🇸", "🇯🇵", "❤️", "1️⃣", "♪", "÷", "+", "①", "Ａ", "ｌｏｖｅ", "Ⅻ", "½", "™",
        "\u{200B}", "\u{200D}", "\u{FE0F}", "\u{0600}", "क्ष", "สวัสดี", "\u{0E33}", "\u{1A64}", "\u{102B}",
        "𠀀", "\u{2F800}", "𝐀", "\u{E0100}", "\u{20E3}",
    ]

    static func randomScalar(using generator: inout SeededGenerator) -> String {
        while true {
            let value: UInt32 = Bool.random(using: &generator)
                ? UInt32.random(in: 0 ... 0x3100, using: &generator)
                : UInt32.random(in: 0 ... 0x10FFFF, using: &generator)
            if let scalar = Unicode.Scalar(value) {
                return String(scalar)
            }
        }
    }

    static func randomText(using generator: inout SeededGenerator) -> String {
        var text = ""
        for _ in 0 ..< Int.random(in: 0 ... 12, using: &generator) {
            if Int.random(in: 0 ..< 5, using: &generator) == 0 {
                text += randomScalar(using: &generator)
            } else {
                text += pieces[Int.random(in: 0 ..< pieces.count, using: &generator)]
            }
        }
        return text
    }

    /// UTF-16 offsets where a composed character starts, plus the end.
    static func characterBoundaries(of text: String) -> Set<Int> {
        var boundaries: Set<Int> = [text.utf16.count]
        for index in text.indices {
            boundaries.insert(index.utf16Offset(in: text))
        }
        return boundaries
    }

    static func describe(_ text: String) -> String {
        text.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
    }
}
