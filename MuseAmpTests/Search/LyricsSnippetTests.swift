import Foundation
@testable import MuseAmp
import Testing

/// Pure functions, off the main actor so a long property run never holds
/// up the main-actor suites running beside it.
nonisolated struct LyricsSnippetTests {
    private func passages(_ query: String, _ lyrics: String, tier: SearchMatchTier = .exact) throws -> [LyricsPassage] {
        let query = try #require(SearchQuery(query))
        return LyricsSnippetBuilder.passages(in: LyricsSnippetBuilder.displayLines(fromLyrics: lyrics), query: query, tier: tier)
    }

    private func highlighted(_ line: LyricsSnippetLine) -> [String] {
        line.text.ranges.map { (line.text.text as NSString).substring(with: $0) }
    }

    private static let song = """
    [00:06.00]霓虹在玻璃上慢慢融化
    [00:26.00]雨滴敲着窗外的心事
    [00:46.00]你好，世界，我还在这里
    [01:06.00]让风吹走所有的忧伤
    [01:26.00]城市的灯一盏一盏亮起
    [02:06.00]让风吹走所有的忧伤
    [02:46.00]明天醒来会是晴天吗
    """

    @Test
    func `a match at the start of the lyrics takes the next line as context`() throws {
        let passage = try #require(passages("霓虹在玻璃上", Self.song).first)
        #expect(passage.lines.map(\.isMatch) == [true, false])
        #expect(passage.lines.map(\.text.text) == ["霓虹在玻璃上慢慢融化", "雨滴敲着窗外的心事"])
        #expect(highlighted(passage.lines[0]) == ["霓虹在玻璃上"])
        #expect(passage.lines[1].text.ranges.isEmpty)
        #expect(passage.startTime == 6)
    }

    @Test
    func `a match at the end of the lyrics takes the previous line as context`() throws {
        let passage = try #require(passages("会是晴天", Self.song).first)
        #expect(passage.lines.map(\.isMatch) == [false, true])
        #expect(passage.lines.map(\.text.text) == ["让风吹走所有的忧伤", "明天醒来会是晴天吗"])
        #expect(passage.startTime == 166)
        #expect(passage.copyText == "明天醒来会是晴天吗")
    }

    @Test
    func `a repeated chorus counts once and uses its first occurrence`() throws {
        let found = try passages("让风吹走所有的忧伤", Self.song)
        #expect(found.count == 1)
        #expect(found.first?.startTime == 66)
        #expect(found.first?.index == 4)
    }

    @Test
    func `repeated timestamps give one passage at the earliest time`() throws {
        let live = """
        [00:06.00]（现场）大家好，北京！
        [01:08.00][03:20.00][03:50.00]让风吹走所有的忧伤
        [02:10.00]一起唱！
        [03:12.00]让风吹走所有的忧伤
        """
        let found = try passages("让风吹走所有的忧伤", live)
        #expect(found.count == 1)
        #expect(found.first?.startTime == 68)
        #expect(found.first?.lines.map(\.text.text) == ["让风吹走所有的忧伤", "一起唱！"])
    }

    @Test
    func `a phrase over two lines shows both lines without context`() throws {
        let lyrics = """
        [00:06.00]末班地铁开往城市的尽头
        [01:03.75]穿过拥挤的人海寻找
        [01:32.62]那一束微弱的光
        [02:01.50]广播说下一站是终点
        """
        let passage = try #require(passages("穿过拥挤的人海寻找那一束", lyrics).first)
        #expect(passage.lines.map(\.isMatch) == [true, true])
        #expect(passage.lines.map(highlighted) == [["穿过拥挤的人海寻找"], ["那一束"]])
        #expect(passage.startTime == 63.75)
        #expect(passage.copyText == "穿过拥挤的人海寻找\n那一束微弱的光")
    }

    @Test
    func `a result row shows the matched lines as one line, without the context line`() throws {
        let overTwoLines = try #require(passages("穿过拥挤的人海寻找那一束", """
        [00:06.00]末班地铁开往城市的尽头
        [01:03.75]穿过拥挤的人海寻找
        [01:32.62]那一束微弱的光
        """).first)
        let joined = overTwoLines.matchedLine
        #expect(joined.text == "穿过拥挤的人海寻找 那一束微弱的光")
        #expect(joined.ranges.map { (joined.text as NSString).substring(with: $0) } == ["穿过拥挤的人海寻找", "那一束"])

        let withContext = try #require(passages("你好", Self.song).first)
        #expect(withContext.lines.count == 2)
        #expect(withContext.matchedLine.text == "你好，世界，我还在这里")
        #expect(withContext.matchedLine.ranges == [NSRange(location: 0, length: 2)])
    }

    @Test
    func `a phrase over three lines shows three lines`() throws {
        let lyrics = """
        [00:01.00]我们走过
        [00:02.00]漫长的
        [00:03.00]夜晚
        [00:04.00]直到天亮
        """
        let passage = try #require(passages("走过漫长的夜晚", lyrics).first)
        #expect(passage.lines.map(\.isMatch) == [true, true, true])
        #expect(passage.lines.map(highlighted) == [["走过"], ["漫长的"], ["夜晚"]])
    }

    @Test
    func `a phrase over more than three lines keeps its highlight on the lines shown`() throws {
        let lyrics = """
        [00:01.00]我们
        [00:02.00]走过
        [00:03.00]漫长
        [00:04.00]夜晚
        """
        let passage = try #require(passages("我们走过漫长夜晚", lyrics).first)
        #expect(passage.lines.count == LyricsSnippetBuilder.maximumMatchedLines)
        #expect(passage.lines.map(highlighted) == [["我们"], ["走过"], ["漫长"]])
    }

    @Test
    func `blank lines inside a match are not shown`() throws {
        let passage = try #require(passages("carry your lantern", "I will carry\n\nyour lantern home").first)
        #expect(passage.lines.map(\.text.text) == ["I will carry", "your lantern home"])
        #expect(passage.lines.map(highlighted) == [["carry"], ["your lantern"]])
    }

    @Test
    func `terms in two lines are highlighted in each line`() throws {
        let passage = try #require(passages("lantern morning", "carry your lantern\nuntil the morning\ncomes").first)
        #expect(passage.lines.map(highlighted) == [["lantern"], ["morning"]])
    }

    @Test
    func `unsynced lyrics have no times`() throws {
        let lines = LyricsSnippetBuilder.displayLines(fromLyrics: "第一行\n\n让风吹走所有的忧伤\n最后一行")
        #expect(lines.isSynced == false)
        let passage = try #require(passages("让风吹走所有的忧伤", "第一行\n\n让风吹走所有的忧伤\n最后一行").first)
        #expect(passage.startTime == nil)
        #expect(passage.lines.map(\.text.text) == ["让风吹走所有的忧伤", "最后一行"])
    }

    @Test
    func `fuzzy passages highlight the characters that matched`() throws {
        let passage = try #require(passages("天青色等焰雨", "天青色等煙雨 而我在等你\n月色被打撈起", tier: .fuzzy).first)
        #expect(highlighted(passage.lines[0]) == ["天青色等", "雨"])
        #expect(try passages("天青色等焰雨", "天青色等煙雨 而我在等你").isEmpty)
    }

    @Test
    func `truncation cuts at a word start and shifts the ranges`() {
        let text = "and I will carry your lantern all the way home"
        let source = HighlightedText(text: text, ranges: [NSRange(location: 22, length: 7)])
        let truncated = LyricsSnippetBuilder.truncatingFront(source, maximumLeadingCharacters: 12)
        #expect(truncated.text == "…carry your lantern all the way home")
        #expect(truncated.ranges == [NSRange(location: 12, length: 7)])
        #expect((truncated.text as NSString).substring(with: truncated.ranges[0]) == "lantern")
    }

    @Test
    func `truncation of chinese cuts at any character`() {
        let text = "我们一起走过城市的每一个角落寻找那一束微弱的光"
        let source = HighlightedText(text: text, ranges: [NSRange(location: 16, length: 3)])
        let truncated = LyricsSnippetBuilder.truncatingFront(source, maximumLeadingCharacters: 4)
        #expect(truncated.text == "…角落寻找那一束微弱的光")
        #expect((truncated.text as NSString).substring(with: truncated.ranges[0]) == "那一束")
    }

    @Test
    func `text whose highlight is near the start is not truncated`() {
        let source = HighlightedText(text: "carry your lantern", ranges: [NSRange(location: 6, length: 4)])
        #expect(LyricsSnippetBuilder.truncatingFront(source, maximumLeadingCharacters: 12) == source)
    }
}
