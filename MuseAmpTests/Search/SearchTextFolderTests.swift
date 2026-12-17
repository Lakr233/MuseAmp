import Foundation
@testable import MuseAmp
import Testing

/// Pure functions, off the main actor so a long property run never holds
/// up the main-actor suites running beside it.
nonisolated struct SearchTextFolderTests {
    private func folded(_ text: String) -> String {
        String(decoding: SearchTextFolder.fold(text), as: UTF16.self)
    }

    // MARK: - SEARCH_DESIGN 3.1

    @Test(arguments: [
        ("臺灣", "台湾"),
        ("後來", "后来"),
        ("看著我", "看着我"),
        ("周傑倫", "周杰伦"),
        ("乾杯", "干杯"),
    ])
    func `traditional chinese folds to simplified one character at a time`(traditional: String, simplified: String) {
        #expect(folded(traditional) == simplified)
    }

    @Test(arguments: [
        ("妳", "你"), ("祂", "他"), ("牠", "它"), ("沈", "沉"), ("峯", "峰"), ("滙", "汇"), ("衹", "只"), ("祇", "只"),
        ("锺", "钟"), ("嶽", "岳"), ("囘", "回"), ("麪", "面"), ("痺", "痹"), ("甦", "苏"), ("擡", "抬"), ("糉", "粽"),
        ("鞦", "秋"), ("韆", "千"), ("矇", "蒙"), ("濛", "蒙"), ("懞", "蒙"), ("竚", "伫"), ("髣", "仿"), ("鬦", "斗"),
        ("拚", "拼"), ("馀", "余"), ("讬", "托"),
    ])
    func `variants that icu leaves apart fold through the supplement`(variant: String, simplified: String) {
        #expect(folded(variant) == simplified)
    }

    /// ICU gives 噁 the form 𫫇 outside the BMP, which Simplified text writes 恶.
    @Test(arguments: ["噁心", "\u{2BAC7}心"])
    func `a form outside the BMP that simplified text does not use folds to the bmp form`(text: String) {
        #expect(folded(text) == "恶心")
    }

    @Test(arguments: [
        ("É", "e"), ("Ａ", "a"), ("①", "1"), ("Beyoncé", "beyonce"), ("Beyonce\u{301}", "beyonce"),
        ("Straße", "strasse"), ("ﬁnd", "find"), ("ｌｏｖｅ", "love"), ("Ⅻ", "xii"),
    ])
    func `case diacritics width and compatibility forms fold away`(input: String, expected: String) {
        #expect(folded(input) == expected)
    }

    @Test
    func `hiragana and half width kana fold to katakana`() {
        #expect(folded("がんだむ") == "ガンダム")
        #expect(folded("ｶﾞﾝﾀﾞﾑ") == "ガンダム")
        #expect(folded("カ\u{3099}") == "ガ")
    }

    @Test
    func `conjoining hangul folds as one syllable`() {
        #expect(folded("\u{1100}\u{1161}\u{11A8}") == "각")
        #expect(folded("각") == "각")
    }

    @Test(arguments: ["Don't", "Don’t", "Don‘t", "Donʼt", "Don′t", "Don´t", "Don`t"])
    func `apostrophes are removed`(text: String) {
        #expect(folded(text) == "dont")
    }

    @Test
    func `zero width characters and variation selectors are removed`() {
        #expect(folded("a\u{200B}b") == "ab")
        #expect(folded("❤️") == "❤")
        #expect(folded("👍🏽") == "👍")
    }

    @Test(arguments: [
        ("a  b", "a b"), ("a\n\nb", "a b"), ("a~b", "a b"), ("a ～ b", "a b"), ("a｜b", "a b"), ("a|b", "a b"),
        ("  a, b!  ", "a b"), ("Mr. & Mrs. Smith-Jones: The Album!", "mr mrs smith jones the album"),
    ])
    func `whitespace and punctuation become one separator`(input: String, expected: String) {
        #expect(folded(input) == expected)
    }

    @Test
    func `separators next to unspaced scripts are dropped`() {
        #expect(folded("看過來 看過來") == folded("看过来看过来"))
        #expect(folded("夜曲 (Live)") == "夜曲live")
        #expect(folded("收銀台播放著ＬＯＶＥ　ＳＯＮＧ") == "收银台播放着love song")
        #expect(folded("ガンダム SEED") == "ガンダムseed")
    }

    @Test
    func `symbols that are not punctuation are kept`() {
        #expect(folded("÷") == "÷")
        #expect(folded("1 + 1") == "1 + 1")
        // Emoji are surrogate pairs, an unspaced script; their joiners are
        // invisible and dropped, in the query as in the text.
        #expect(folded("Family 👨‍👩‍👧 Song") == "family👨👩👧song")
    }

    @Test
    func `punctuation only folds to nothing`() {
        #expect(SearchTextFolder.fold("!!!").isEmpty)
        #expect(SearchTextFolder.fold(" \u{200B}\n").isEmpty)
    }

    // MARK: - Sources

    @Test
    func `sources point at the composed character each unit came from`() {
        let ligature = SearchTextFolder.foldWithSources("ﬁnd")
        #expect(ligature.units == Array("find".utf16))
        #expect(ligature.sources == [0, 0, 1, 2])
        #expect(ligature.ends == [1, 1, 2, 3])
        #expect(ligature.sourceRange(of: 0 ..< 3) == NSRange(location: 0, length: 2))

        let decomposed = SearchTextFolder.foldWithSources("Beyonce\u{301}!")
        #expect(decomposed.sourceRange(of: 0 ..< 7) == NSRange(location: 0, length: 8))

        let emoji = SearchTextFolder.foldWithSources("Family 👨‍👩‍👧 Song")
        let start = emoji.units.firstIndex(of: 0xD83D) ?? 0
        #expect(emoji.sourceRange(of: start ..< start + 6) == NSRange(location: 7, length: 8))
    }

    @Test
    func `folded lines join with a separator only between spaced text`() {
        let chinese = SearchTextFolder.foldLines(["穿過擁擠的人海尋找", "那一束微弱的光"])
        #expect(String(decoding: chinese.units, as: UTF16.self) == "穿过拥挤的人海寻找那一束微弱的光")
        #expect(chinese.lineStarts == [0, 9])
        #expect(chinese.line(containing: 8) == 0)
        #expect(chinese.line(containing: 9) == 1)

        let english = SearchTextFolder.foldLines(["I will carry", "", "your lantern home"])
        #expect(String(decoding: english.units, as: UTF16.self) == "i will carry your lantern home")
        #expect(english.range(ofLine: 0) == 0 ..< 12)
        #expect(english.range(ofLine: 1).isEmpty)
        #expect(english.range(ofLine: 2) == 13 ..< 30)
        #expect(english.line(containing: 13) == 2)
    }

    // MARK: - Table

    @Test
    func `table values are already folded`() {
        let table = SearchCharacterTable.values
        let markers: Set<UInt16> = [SearchCharacterTable.drop, SearchCharacterTable.complex, SearchCharacterTable.separator]
        var unstable: [String] = []
        for unit in 0 ..< table.count {
            let value = table[unit]
            if !markers.contains(value), table[Int(value)] != value {
                unstable.append(String(unit, radix: 16))
            }
        }
        #expect(unstable.isEmpty, "units whose folded value folds again: \(unstable.prefix(20))")
    }

    /// `joinsNeighbour` skips the cluster probe for general categories that
    /// no cluster rule joins; this checks that shortcut against the
    /// platform's own rules for every BMP scalar.
    @Test
    func `the joining shortcut agrees with the platform cluster rules`() {
        var disagreements: [String] = []
        for value in UInt32(0) ... 0xFFFF {
            guard let scalar = Unicode.Scalar(value) else {
                continue
            }
            var afterLetter = String.UnicodeScalarView()
            afterLetter.append("a")
            afterLetter.append(scalar)
            var beforeLetter = String.UnicodeScalarView()
            beforeLetter.append(scalar)
            beforeLetter.append("a")
            let probed = String(afterLetter).count == 1 || String(beforeLetter).count == 1
                || SearchCharacterTable.isJamo(UInt16(value))
            if probed != SearchCharacterTable.joinsNeighbour(scalar) {
                disagreements.append(String(value, radix: 16))
            }
        }
        #expect(disagreements.isEmpty, "\(disagreements.prefix(20))")
    }

    // MARK: - Properties

    @Test
    func `folding keeps sources on character boundaries and is idempotent`() {
        var generator = SeededGenerator(seed: 0x5EA2C4)
        var failures: [String] = []
        for _ in 0 ..< 20000 {
            let text = SearchTestText.randomText(using: &generator)
            let result = SearchTextFolder.foldWithSources(text)
            let boundaries = SearchTestText.characterBoundaries(of: text)
            let length = text.utf16.count
            var problem: String?
            if result.units != SearchTextFolder.fold(text) {
                problem = "fold and foldWithSources differ"
            } else if result.units.count != result.sources.count || result.units.count != result.ends.count {
                problem = "source counts"
            } else if result.units.first == SearchCharacterTable.separator || result.units.last == SearchCharacterTable.separator {
                problem = "separator at an end"
            } else {
                var previousSource = 0
                for (index, unit) in result.units.enumerated() {
                    let source = result.sources[index]
                    let end = result.ends[index]
                    if index > 0, unit == SearchCharacterTable.separator, result.units[index - 1] == SearchCharacterTable.separator {
                        problem = "separator run"
                    } else if !(source >= 0 && source < end && end <= length) || source < previousSource {
                        problem = "source out of order or out of bounds"
                    } else if !boundaries.contains(source) || !boundaries.contains(end) {
                        problem = "source splits a composed character"
                    }
                    if problem != nil {
                        break
                    }
                    previousSource = source
                }
            }
            if problem == nil, SearchTextFolder.fold(String(decoding: result.units, as: UTF16.self)) != result.units {
                problem = "folding twice changes the text"
            }
            if let problem {
                failures.append("\(problem): \(SearchTestText.describe(text))")
            }
        }
        #expect(failures.isEmpty, "\(failures.count) failures, first: \(failures.prefix(5))")
    }
}
