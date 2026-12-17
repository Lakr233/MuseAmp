import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

/// One row of the example table in SEARCH_DESIGN 3.8.
nonisolated struct SearchExampleRow: Sendable, CustomTestStringConvertible {
    enum Expected: Sendable {
        /// Matches in the exact tier with these highlights.
        case exact([NSRange])
        /// Misses the exact tier, matches the fuzzy tier (band 0) with these
        /// highlights.
        case fuzzy([NSRange])
        /// Matches in neither tier.
        case noMatch
    }

    let query: String
    let text: String
    let expected: Expected

    init(_ query: String, _ text: String, _ expected: Expected) {
        self.query = query
        self.text = text
        self.expected = expected
    }

    var testDescription: String {
        "\(query) in \(text.replacingOccurrences(of: "\n", with: "⏎"))"
    }
}

private nonisolated func ranges(_ pairs: (Int, Int)...) -> [NSRange] {
    pairs.map { NSRange(location: $0.0, length: $0.1) }
}

/// Pure functions, off the main actor so a long property run never holds
/// up the main-actor suites running beside it.
nonisolated struct SearchMatcherTests {
    nonisolated static let exampleRows: [SearchExampleRow] = [
        .init("台湾", "臺灣的歌", .exact(ranges((0, 2)))),
        .init("後來", "皇后来了", .exact(ranges((1, 2)))),
        .init("爱你", "我愛妳", .exact(ranges((1, 2)))),
        .init("沉默", "沈默是金", .exact(ranges((0, 2)))),
        .init("周傑倫", "周杰伦", .exact(ranges((0, 3)))),
        .init("著", "看著我", .exact(ranges((1, 1)))),
        .init("干杯", "乾杯", .exact(ranges((0, 2)))),
        .init("beyonce", "Beyoncé", .exact(ranges((0, 7)))),
        .init("beyonce", "Beyonce\u{301}", .exact(ranges((0, 8)))),
        .init("strasse", "Straße", .exact(ranges((0, 6)))),
        .init("stras", "Straße 12", .exact(ranges((0, 5)))),
        .init("fin", "ﬁnd", .exact(ranges((0, 2)))),
        .init("ｌｏｖｅ　ｓｏｎｇ", "收銀台播放著ＬＯＶＥ　ＳＯＮＧ", .exact(ranges((6, 9)))),
        .init("dont stop", "Don’t Stop Me Now", .exact(ranges((0, 10)))),
        .init("acdc", "AC/DC", .exact(ranges((0, 5)))),
        .init("acdc", "Mac DC", .noMatch),
        .init("thea", "The Apple", .noMatch),
        .init("them", "The Apple", .noMatch),
        .init("jaychou", "Jay Chou", .exact(ranges((0, 8)))),
        .init("smith jones", "Mr. & Mrs. Smith-Jones: The Album!", .exact(ranges((11, 11)))),
        .init("story love", "Love Story", .exact(ranges((0, 4), (5, 5)))),
        .init("lo", "Love Story", .exact(ranges((0, 2)))),
        .init("lo", "Hello", .noMatch),
        .init("e", "Café", .noMatch),
        .init("rnb", "R&B Nights", .noMatch),
        .init("夜曲 live", "夜曲 (Live)", .exact(ranges((0, 8)))),
        .init("がんだむ", "ガンダム", .exact(ranges((0, 4)))),
        .init("ｶﾞﾝﾀﾞﾑ", "ガンダム", .exact(ranges((0, 4)))),
        .init("👨‍👩‍👧", "Family 👨‍👩‍👧 Song", .exact(ranges((7, 8)))),
        .init("看过来看过来", "對面的女孩看過來 看過來", .exact(ranges((5, 7)))),
        .init("人海寻找那一束", "穿過擁擠的人海尋找\n那一束微弱的光", .exact(ranges((5, 8)))),
        .init("carry your lantern", "I will carry\nyour lantern home", .exact(ranges((7, 18)))),
        .init("天青 等你", "天青色等煙雨 而我在等你", .exact(ranges((0, 2), (10, 2)))),
        .init("周杰论", "周杰倫", .fuzzy(ranges((0, 2)))),
        .init("周杰论", "周杰倫 (Live)", .fuzzy(ranges((0, 2)))),
        .init("双截棍", "雙節棍", .fuzzy(ranges((0, 1), (2, 1)))),
        .init("爱你的", "我最想你的夜", .noMatch),
        .init("天青色等焰雨", "天青色等煙雨 而我在等你", .fuzzy(ranges((0, 4), (5, 1)))),
        .init("天青色烟雨", "天青色等煙雨", .fuzzy(ranges((0, 3), (4, 2)))),
        .init("让风带走所有的忧伤", "讓風吹走所有的憂傷", .fuzzy(ranges((0, 2), (3, 6)))),
        .init("lvoe story", "Love Story", .fuzzy(ranges((0, 4), (5, 5)))),
        .init("bohemain", "Bohemian Rhapsody", .fuzzy(ranges((0, 8)))),
        .init("rapsody", "Bohemian Rhapsody", .fuzzy(ranges((9, 8)))),
        .init("michel jackson", "Michael Jackson", .fuzzy(ranges((0, 7), (8, 7)))),
        .init("theer", "There You Go", .fuzzy(ranges((0, 5)))),
        // † "u" starts no word.
        .init("i love u", "I Love You", .noMatch),
    ]

    @Test(arguments: exampleRows)
    func `example table row`(row: SearchExampleRow) throws {
        let query = try #require(SearchQuery(row.query))
        let fields = [SearchFieldText(role: .name, text: row.text)]
        let exact = SearchMatcher.matchMetadata(fields, query: query, tier: .exact)
        let fuzzy = SearchMatcher.matchMetadata(fields, query: query, tier: .fuzzy)
        switch row.expected {
        case let .exact(expected):
            #expect(exact != nil)
            #expect(exact?.isFuzzy == false)
            #expect(fuzzy == exact, "the fuzzy tier keeps exact matches")
            #expect(SearchMatcher.highlight(row.text, query: query).ranges == expected)
        case let .fuzzy(expected):
            #expect(exact == nil)
            #expect(fuzzy?.band == 0)
            #expect(fuzzy?.isFuzzy == true)
            #expect(fuzzy?.edits == 1)
            #expect(SearchMatcher.highlight(row.text, query: query, allowsFuzzy: true).ranges == expected)
        case .noMatch:
            #expect(exact == nil)
            #expect(fuzzy == nil)
        }
    }

    @Test
    func `a query of punctuation only is no query`() {
        #expect(SearchQuery("!!!") == nil)
        #expect(SearchQuery("  \u{200B} ") == nil)
    }

    // MARK: - Lyrics rows

    @Test(arguments: [
        ("人海寻找那一束", ["穿過擁擠的人海尋找", "那一束微弱的光"], ["人海尋找", "那一束"]),
        ("carry your lantern", ["I will carry", "your lantern home"], ["carry", "your lantern"]),
    ])
    func `a phrase across a line break is shown as two lines`(query: String, lines: [String], highlighted: [String]) throws {
        let query = try #require(SearchQuery(query))
        let match = try #require(SearchMatcher.matchLyrics(SearchTextFolder.foldLines(lines), metadata: [], query: query, tier: .exact))
        #expect(match.kind == .phraseAcrossLines)
        #expect(match.lines == 0 ... 1)

        let passage = try #require(LyricsSnippetBuilder.passages(in: LyricsDisplayLines(texts: lines, times: []), query: query).first)
        #expect(passage.lines.map(\.isMatch) == [true, true])
        let shown = passage.lines.map { line in
            line.text.ranges.map { (line.text.text as NSString).substring(with: $0) }.joined(separator: "|")
        }
        #expect(shown == highlighted)
    }

    @Test
    func `terms of a query may fall in one line`() throws {
        let query = try #require(SearchQuery("天青 等你"))
        let lyrics = SearchTextFolder.foldLines(["天青色等煙雨 而我在等你", "月色被打撈起"])
        let match = try #require(SearchMatcher.matchLyrics(lyrics, metadata: [], query: query, tier: .exact))
        #expect(match.kind == .termsInLine)
        #expect(match.lines == 0 ... 0)
    }

    @Test
    func `terms of a query may fall in two adjacent lines but not further apart`() throws {
        let query = try #require(SearchQuery("lantern morning"))
        let adjacent = SearchTextFolder.foldLines(["carry your lantern", "", "until the morning"])
        let match = try #require(SearchMatcher.matchLyrics(adjacent, metadata: [], query: query, tier: .exact))
        #expect(match.kind == .termsInTwoLines)
        #expect(match.lines == 0 ... 2)

        let apart = SearchTextFolder.foldLines(["carry your lantern", "through the night", "until the morning"])
        #expect(SearchMatcher.matchLyrics(apart, metadata: [], query: query, tier: .exact) == nil)
    }

    /// † 我: lyrics are not searched for one Chinese character.
    @Test
    func `a single chinese character searches metadata only`() throws {
        let query = try #require(SearchQuery("我"))
        #expect(query.searchesLyrics == false)
        let lyrics = SearchTextFolder.foldLines(["我把名字写在潮湿的街角"])
        #expect(SearchMatcher.matchLyrics(lyrics, metadata: [], query: query, tier: .fuzzy) == nil)
        #expect(SearchMatcher.matchMetadata([SearchFieldText(role: .name, text: "我愛妳")], query: query, tier: .exact) != nil)
    }

    /// † 周杰伦 天青色等烟雨: a lyrics hit, and the artist is highlighted too.
    @Test
    func `terms missing from the lyrics may match the artist`() throws {
        let query = try #require(SearchQuery("周杰伦 天青色等烟雨"))
        let metadata = [
            SearchFieldText(role: .name, text: "青花瓷"),
            SearchFieldText(role: .artist, text: "周杰倫"),
        ]
        let lyrics = SearchTextFolder.foldLines(["素胚勾勒出青花筆鋒濃轉淡", "天青色等煙雨 而我在等你"])
        let match = try #require(SearchMatcher.matchLyrics(lyrics, metadata: metadata, query: query, tier: .exact))
        #expect(match.kind == .termsWithMetadata)
        #expect(match.lines == 1 ... 1)
        #expect(match.band == 1)
        #expect(SearchMatcher.highlight("周杰倫", query: query).ranges == ranges((0, 3)))

        let withoutArtist = [SearchFieldText(role: .name, text: "青花瓷")]
        #expect(SearchMatcher.matchLyrics(lyrics, metadata: withoutArtist, query: query, tier: .exact) == nil)
    }

    @Test
    func `long spaced queries may miss terms in the fuzzy tier only`() throws {
        let query = try #require(SearchQuery("we will carry the lantern home"))
        #expect(query.allowedMissingTerms == 1)
        let lyrics = SearchTextFolder.foldLines(["we will carry a lantern home"])
        #expect(SearchMatcher.matchLyrics(lyrics, metadata: [], query: query, tier: .exact) == nil)
        let fuzzy = try #require(SearchMatcher.matchLyrics(lyrics, metadata: [], query: query, tier: .fuzzy))
        #expect(fuzzy.band == 0)
        #expect(fuzzy.edits == SearchMatcher.missingTermPenalty)
    }

    // MARK: - Seed library

    private static let simplifiedRain = """
    [ti:霓虹下的雨]
    [ar:林夏]
    [00:06.00]霓虹在玻璃上慢慢融化
    [01:06.00]让风吹走所有的忧伤
    [01:26.00]城市的灯一盏一盏亮起
    [02:06.00]让风吹走所有的忧伤
    """
    private static let traditionalStreet = """
    [ti:風吹過的街道]
    [ar:陳靜]
    [00:06.00]風吹過的街道
    [00:45.50]落葉在腳邊打轉
    [01:25.00]讓風吹走所有的憂傷
    [02:04.50]我們曾在這裡等待黃昏
    """
    private static let simplifiedSubway = """
    [ti:末班地铁]
    [00:06.00]末班地铁开往城市的尽头
    [00:34.88]车窗映着疲惫的脸
    [01:03.75]穿过拥挤的人海寻找
    [01:32.62]那一束微弱的光
    [02:01.50]广播说下一站是终点
    """
    private static let traditionalSea = """
    [ti:記憶裡的海]
    [00:06.00]記憶裡的海，藍得透明
    [00:47.50]浪花一次次親吻沙灘
    [01:29.00]穿過擁擠的人海尋找
    [02:10.50]那一束微弱的光
    [02:52.00]貝殼裡藏著你的聲音
    """

    @Test
    func `seed lyrics match in both chinese scripts`() throws {
        let chorus = try #require(SearchQuery("让风吹走所有的忧伤"))
        let split = try #require(SearchQuery("穿过拥挤的人海寻找那一束"))
        func matches(_ query: SearchQuery, _ lyrics: String) -> SearchLyricsMatch? {
            let lines = LyricsSnippetBuilder.displayLines(fromLyrics: lyrics)
            return SearchMatcher.matchLyrics(SearchTextFolder.foldLines(lines.texts), metadata: [], query: query, tier: .exact)
        }
        #expect(matches(chorus, Self.simplifiedRain)?.kind == .phraseInLine)
        #expect(matches(chorus, Self.traditionalStreet)?.kind == .phraseInLine)
        #expect(matches(chorus, Self.simplifiedSubway) == nil)
        #expect(matches(split, Self.simplifiedSubway)?.kind == .phraseAcrossLines)
        #expect(matches(split, Self.traditionalSea)?.kind == .phraseAcrossLines)
        #expect(matches(split, Self.traditionalStreet) == nil)
        #expect(matches(chorus, Self.simplifiedRain)?.band == 2)
    }

    // MARK: - Metadata bands

    @Test
    func `metadata bands follow where the terms matched`() throws {
        let fields = [
            SearchFieldText(role: .name, text: "Love Story"),
            SearchFieldText(role: .artist, text: "Taylor Swift"),
            SearchFieldText(role: .album, text: "Fearless"),
        ]
        func band(_ text: String, _ tier: SearchMatchTier = .exact) throws -> Int? {
            try SearchMatcher.matchMetadata(fields, query: #require(SearchQuery(text)), tier: tier)?.band
        }
        #expect(try band("love") == 3)
        #expect(try band("love story") == 3)
        #expect(try band("story") == 2)
        #expect(try band("story taylor") == 2)
        #expect(try band("love fearless") == 1)
        #expect(try band("fearless") == 1)
        #expect(try band("lvoe", .fuzzy) == 0)
        #expect(try band("lvoe") == nil)
        #expect(try band("hello") == nil)
    }

    @Test
    func `match qualities are ordered from fuzzy to exact`() throws {
        let field = SearchTextFolder.fold("Love Story Lovely")
        func quality(_ text: String) throws -> SearchMatchQuality? {
            try SearchMatcher.bestQuality(of: #require(SearchQuery(text)).phrase, in: field)
        }
        #expect(try quality("love story lovely") == .exact)
        #expect(try quality("love") == .prefix)
        #expect(try quality("story") == .wordStart)
        #expect(try quality("ovel") == .contains)
        #expect(try quality("storylovely") == .joined)
        #expect(SearchMatchQuality.fuzzy < .joined)
        #expect(SearchMatchQuality.joined < .contains)
        #expect(SearchMatchQuality.prefix < .exact)
    }

    // MARK: - Highlight properties

    @Test
    func `highlights stay inside the text on character boundaries`() {
        var generator = SeededGenerator(seed: 0x416C)
        var failures: [String] = []
        for _ in 0 ..< 10000 {
            let text = SearchTestText.randomText(using: &generator)
            let characters = Array(text)
            var queryText: String
            if !characters.isEmpty, Bool.random(using: &generator) {
                let start = Int.random(in: 0 ..< characters.count, using: &generator)
                let end = Int.random(in: start ... min(characters.count, start + 6), using: &generator)
                queryText = String(characters[start ..< end])
            } else {
                queryText = SearchTestText.randomText(using: &generator)
            }
            guard let query = SearchQuery(queryText) else {
                continue
            }
            let boundaries = SearchTestText.characterBoundaries(of: text)
            let length = text.utf16.count
            for allowsFuzzy in [false, true] {
                var previousEnd = -1
                for range in SearchMatcher.highlight(text, query: query, allowsFuzzy: allowsFuzzy).ranges {
                    let valid = range.length > 0 && range.location > previousEnd && NSMaxRange(range) <= length
                        && boundaries.contains(range.location) && boundaries.contains(NSMaxRange(range))
                    if !valid {
                        failures.append("\(SearchTestText.describe(text)) / \(SearchTestText.describe(queryText)) / \(range)")
                        break
                    }
                    previousEnd = NSMaxRange(range)
                }
            }
            // Exercises the lyrics path on the same text; must not trap.
            _ = LyricsSnippetBuilder.passages(
                in: LyricsDisplayLines(texts: text.components(separatedBy: "\n"), times: []),
                query: query,
                tier: .fuzzy,
            )
        }
        #expect(failures.isEmpty, "\(failures.count) failures, first: \(failures.prefix(5))")
    }

    // MARK: - Characters outside the BMP

    /// ICU gives 168 BMP Traditional characters a Simplified form outside the
    /// BMP. The table keeps the Traditional one, and the Simplified one folds
    /// to it, so either spelling finds the other.
    @Test
    func `Simplified forms outside the BMP find their Traditional character and back`() throws {
        var pairs: [(traditional: String, simplified: String)] = []
        for value in UInt32(0x3400) ... 0x9FFF {
            guard let scalar = Unicode.Scalar(value) else {
                continue
            }
            let simplified = ChineseVariantSupplement.simplify(String(scalar))
            if simplified.unicodeScalars.count == 1, let first = simplified.unicodeScalars.first, first.value > 0xFFFF {
                pairs.append((String(scalar), simplified))
            }
        }
        #expect(pairs.count >= 100)
        let unequal = pairs.filter { SearchTextFolder.fold($0.traditional) != SearchTextFolder.fold($0.simplified) }
        #expect(unequal.isEmpty, "\(unequal.count) pairs differ, first: \(unequal.prefix(5))")
        // Two Traditional characters that share one Simplified form fold alike.
        #expect(SearchTextFolder.fold("蒍") == SearchTextFolder.fold("蔿"))

        let simplifiedQuery = try #require(SearchQuery("\u{2B8B8}心"))
        let traditional = SearchMatcher.highlight("好僤心", query: simplifiedQuery)
        #expect(traditional.ranges == ranges((1, 2)))
        let traditionalQuery = try #require(SearchQuery("僤心"))
        let simplified = SearchMatcher.highlight("好\u{2B8B8}心", query: traditionalQuery)
        #expect(simplified.ranges == ranges((1, 3)))
    }

    /// Rare Han characters of one block share their first UTF-16 unit, so a
    /// fuzzy match must not count a different character as equal.
    @Test
    func `a fuzzy highlight leaves out a different character outside the BMP`() throws {
        let query = try #require(SearchQuery("𠀀𠀁𠀂𠀃"))
        let field = [SearchFieldText(role: .name, text: "𠀀𠀁𠀂𠀄")]
        #expect(SearchMatcher.matchMetadata(field, query: query, tier: .exact) == nil)
        #expect(SearchMatcher.matchMetadata(field, query: query, tier: .fuzzy)?.isFuzzy == true)
        let highlighted = SearchMatcher.highlight("𠀀𠀁𠀂𠀄", query: query, allowsFuzzy: true)
        #expect(highlighted.ranges == ranges((0, 6)))
    }
}
