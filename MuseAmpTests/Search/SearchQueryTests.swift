import Foundation
@testable import MuseAmp
import Testing

/// Pure functions, off the main actor so a long property run never holds
/// up the main-actor suites running beside it.
nonisolated struct SearchQueryTests {
    private func query(_ text: String) throws -> SearchQuery {
        try #require(SearchQuery(text))
    }

    private func term(_ text: String) -> SearchTerm {
        SearchTerm(units: SearchTextFolder.fold(text))
    }

    @Test
    func `terms are folded split on whitespace and deduplicated`() throws {
        let love = try query("  Love LOVE　story ")
        #expect(love.text == "Love LOVE　story")
        #expect(love.foldedKey == "love love story")
        #expect(love.terms.map { String(decoding: $0.units, as: UTF16.self) } == ["love", "story"])
        #expect(try query("a b c d e f g h i j").terms.count == SearchQuery.maximumTermCount)
        #expect(try query("AC/DC").terms.map(\.units) == [Array("ac dc".utf16)])
        #expect(try query("AC/DC").phrase.joinedUnits == Array("acdc".utf16))
    }

    @Test
    func `lyrics are searched from two unspaced characters or three letters`() throws {
        #expect(try query("我").searchesLyrics == false)
        #expect(try query("我们").searchesLyrics)
        #expect(try query("lo").searchesLyrics == false)
        #expect(try query("lov").searchesLyrics)
    }

    @Test
    func `a query looks like lyrics from five unspaced characters or three terms`() throws {
        #expect(try query("让风吹走所").looksLikeLyrics)
        #expect(try query("让风吹走").looksLikeLyrics == false)
        #expect(try query("carry your lantern").looksLikeLyrics)
        #expect(try query("your lantern").looksLikeLyrics == false)
    }

    @Test
    func `an exact title is the whole query, whatever its case, width or script`() throws {
        #expect(try query("你好").isExactTitle("你好"))
        #expect(try query(" Hello World ").isExactTitle("hello  WORLD"))
        #expect(try query("hello").isExactTitle("ＨＥＬＬＯ"))
        #expect(try query("后来").isExactTitle("後來"))
        #expect(try query("你好").isExactTitle("你好吗") == false)
        #expect(try query("你好").isExactTitle("说你好") == false)
        #expect(try query("hello").isExactTitle("Hello World") == false)
    }

    @Test
    func `long spaced queries may miss terms`() throws {
        #expect(try query("one two three").allowedMissingTerms == 0)
        #expect(try query("one two three four").allowedMissingTerms == 1)
        #expect(try query("one two three four five six seven").allowedMissingTerms == 2)
        #expect(try query("让风 吹走 所有 忧伤").allowedMissingTerms == 0)
    }

    @Test
    func `fuzzy tolerance grows with the term`() {
        #expect(term("周杰").fuzzyTolerance(inLyrics: false) == 0)
        #expect(term("周杰论").fuzzyTolerance(inLyrics: false) == 1)
        #expect(term("周杰论").fuzzyTolerance(inLyrics: true) == 0)
        #expect(term("天青色烟").fuzzyTolerance(inLyrics: true) == 0)
        #expect(term("天青色烟雨").fuzzyTolerance(inLyrics: true) == 1)
        #expect(term("让风带走所有的忧伤").fuzzyTolerance(inLyrics: true) == 2)
        #expect(term("the").fuzzyTolerance(inLyrics: false) == 0)
        #expect(term("lvoe").fuzzyTolerance(inLyrics: false) == 1)
        #expect(term("bohemain").fuzzyTolerance(inLyrics: false) == 1)
        #expect(term("rhapsodies").fuzzyTolerance(inLyrics: false) == 2)
    }
}
