//
//  LibraryIndexKeyTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import SQLite3
import Testing

struct LibraryIndexKeyTests {
    private func letter(_ text: String, _ kind: LibraryIndexKey.Kind = .title) -> String {
        LibraryIndexKey.make(text, kind: kind).letter
    }

    // MARK: LIBRARY_UI_DESIGN 6 table

    @Test
    func `Chinese uses word-aware pinyin`() {
        #expect(letter("周杰伦", .artist) == "Z")
        #expect(letter("长城") == "C")
        #expect(letter("长大") == "Z")
        #expect(letter("乐队的夏天") == "Y")
        #expect(letter("重庆") == "C")
        #expect(letter("重要") == "Z")
    }

    @Test
    func `artist names read listed surnames by their special reading`() {
        #expect(letter("曾轶可", .artist) == "Z")
        #expect(letter("单依纯", .artist) == "S")
        #expect(letter("單依純", .artist) == "S")
        #expect(letter("尉迟恭", .artist) == "Y")
        #expect(letter("解晓东", .artist) == "X")
        #expect(letter("区瑞强", .artist) == "O")
        // Titles and longer names use the ordinary reading.
        #expect(letter("曾轶可", .title) == "C")
        #expect(letter("单依纯", .album) == "D")
        #expect(letter("单身情歌", .artist) == "D")
        #expect(letter("曾", .artist) == "C")
    }

    @Test
    func `leading brackets, quotes and punctuation are skipped`() {
        #expect(letter("《成都》") == "C")
        #expect(letter("(What's the Story) Morning Glory?", .album) == "W")
        #expect(letter("“Heroes”", .album) == "H")
        #expect(letter("...And Justice for All", .album) == "A")
    }

    @Test
    func `a leading English article is dropped when another word follows`() {
        #expect(letter("The Beatles", .artist) == "B")
        #expect(letter("A Hard Day's Night", .album) == "H")
        #expect(letter("An Awesome Wave", .album) == "A")
        #expect(letter("The The", .artist) == "T")
        #expect(letter("A-ha", .artist) == "A")
        #expect(letter("A") == "A")
        #expect(letter("The") == "T")
        #expect(letter("Theory of a Deadman", .artist) == "T")
    }

    @Test
    func `other scripts are romanized`() {
        #expect(letter("あいみょん", .artist) == "A")
        #expect(letter("김광석", .artist) == "G")
        #expect(letter("Кино", .artist) == "K")
        #expect(letter("ガンダム") == "G")
        #expect(letter("ｶﾞﾝﾀﾞﾑ") == "G")
    }

    @Test
    func `Latin letters lose their accents`() {
        #expect(letter("Édith Piaf", .artist) == "E")
        #expect(letter("Øyvind", .artist) == "O")
        #expect(letter("Ærøskøbing") == "A")
        #expect(letter("ßtraße") == "S")
        #expect(letter("Ｂｅｙｏｎｃé", .artist) == "B")
    }

    @Test(arguments: ["1975", "!!!", "÷", "", "   ", "🎵🎶", "2Pac", "＃1", "+44", "① Love"])
    func `digits, symbols and empty text go to the number sign`(text: String) {
        #expect(letter(text) == "#")
    }

    // MARK: Sort key

    @Test
    func `the number sign sorts after Z`() {
        let zebra = LibraryIndexKey.make("Zebra", kind: .title).sortKey
        let number = LibraryIndexKey.make("1975", kind: .title).sortKey
        #expect(zebra < number)
        #expect(Array(zebra.utf8).lexicographicallyPrecedes(Array(number.utf8)))
    }

    @Test
    func `Chinese and Latin titles mix inside a letter by reading`() {
        let names = ["Zoo", "周杰伦", "Zhou", "张学友", "Zhang"]
        let sorted = names.sorted { LibraryIndexKey.make($0, kind: .artist).sortKey < LibraryIndexKey.make($1, kind: .artist).sortKey }
        #expect(sorted == ["Zhang", "张学友", "Zhou", "周杰伦", "Zoo"])
    }

    @Test
    func `Traditional and Simplified spellings read the same`() {
        let simplified = LibraryIndexKey.make("后来的我们", kind: .title)
        let traditional = LibraryIndexKey.make("後來的我們", kind: .title)
        #expect(Array(simplified.sortKey.utf8) == Array(traditional.sortKey.utf8))
        #expect(simplified.letter == "H")
    }

    @Test
    func `sort keys are NFC, so equal text gives equal bytes`() {
        let composed = LibraryIndexKey.make("ガンダム", kind: .title)
        #expect(Array(LibraryIndexKey.make("ｶﾞﾝﾀﾞﾑ", kind: .title).sortKey.utf8) == Array(composed.sortKey.utf8))
        let decomposed = LibraryIndexKey.make("ガンダム".decomposedStringWithCanonicalMapping, kind: .title)
        #expect(Array(decomposed.sortKey.utf8) == Array(composed.sortKey.utf8))
        #expect(composed.sortKey == composed.sortKey.precomposedStringWithCanonicalMapping)
        #expect(Array(composed.sortKey.utf8) == Array(composed.sortKey.precomposedStringWithCanonicalMapping.utf8))
    }

    @Test
    func `the sort key has the documented form`() {
        let key = LibraryIndexKey.make("The Beatles", kind: .artist)
        #expect(key.sortKey == "B\u{1}beatles\u{1}the beatles")
        #expect(LibraryIndexKey.make("1975", kind: .album).sortKey == "~\u{1}1975\u{1}1975")
        #expect(LibraryIndexKey.make("", kind: .album).sortKey == "~\u{1}\u{1}")
        #expect(LibraryIndexKey.algorithmVersion >= 1)
    }

    @Test
    func `row order equals section order, in Swift and in SQLite`() throws {
        let keys = Self.sampleNames.enumerated().map { index, name in
            LibraryIndexKey.make(name, kind: index.isMultiple(of: 3) ? .artist : .title)
        }
        let byBytes = keys.sorted { Array($0.sortKey.utf8).lexicographicallyPrecedes(Array($1.sortKey.utf8)) }
        let bySwift = keys.sorted { $0.sortKey < $1.sortKey }
        #expect(byBytes.map(\.sortKey) == bySwift.map(\.sortKey))
        #expect(try Self.sqliteOrder(of: keys.map(\.sortKey)) == byBytes.map(\.sortKey))

        // Letters are contiguous, A to Z, with "#" last.
        var runs: [String] = []
        for key in byBytes where runs.last != key.letter {
            runs.append(key.letter)
        }
        #expect(runs.count == Set(runs).count, "\(runs)")
        #expect(runs.last == "#")
        #expect(runs.dropLast() == runs.dropLast().sorted()[...])
        #expect(runs.count >= 15)
    }

    @Test
    func `concurrent callers get the same keys as one caller`() async {
        let names = Array(Self.sampleNames.prefix(60))
        let serial = names.map { LibraryIndexKey.make($0, kind: .artist) }
        let parallel = await withTaskGroup(of: [LibraryIndexKey].self) { group in
            for _ in 0 ..< 8 {
                group.addTask { names.map { LibraryIndexKey.make($0, kind: .artist) } }
            }
            var results: [[LibraryIndexKey]] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
        #expect(parallel.count == 8)
        for result in parallel {
            #expect(result == serial)
        }
    }
}

private extension LibraryIndexKeyTests {
    static let sampleNames: [String] = [
        "周杰伦", "曾轶可", "单依纯", "长城", "长大", "乐队的夏天", "重庆", "重要", "《成都》",
        "(What's the Story) Morning Glory?", "The Beatles", "あいみょん", "김광석", "Кино",
        "1975", "!!!", "÷", "", "🎵", "The The", "A-ha", "A", "Øyvind", "Ærøskøbing", "ßtraße",
        "Édith Piaf", "宇多田ヒカル", "後來的我們", "后来的我们", "Zebra", "Zhou", "Abba", "abba",
        "ABBA", "Adele", "Bjork", "Björk", "Coldplay", "陈奕迅", "Daft Punk", "邓紫棋", "Eminem",
        "Fleetwood Mac", "范玮琪", "Gorillaz", "郭富城", "Hall & Oates", "黄霑", "Imagine Dragons",
        "Jay-Z", "金池", "Kanye West", "李宗盛", "Lorde", "Muse", "莫文蔚", "Nirvana", "欧阳娜娜",
        "Oasis", "朴树", "Queen", "齐秦", "Radiohead", "任贤齐", "Sade", "孙燕姿", "Toto", "陶喆",
        "U2", "Vampire Weekend", "王菲", "Weezer", "许巍", "XTC", "杨千嬅", "Yes", "张学友", "ZZ Top",
        "2Pac", "+44", "ガンダム", "ｶﾞﾝﾀﾞﾑ", "Sigur Rós", "Mötley Crüe",
    ]

    /// The order SQLite gives with its default binary collation.
    static func sqliteOrder(of values: [String]) throws -> [String] {
        var database: OpaquePointer?
        guard sqlite3_open(":memory:", &database) == SQLITE_OK else {
            sqlite3_close(database)
            throw SQLiteFailure()
        }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, "CREATE TABLE k (id INTEGER PRIMARY KEY, v TEXT NOT NULL)", nil, nil, nil) == SQLITE_OK else {
            throw SQLiteFailure()
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for value in values {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "INSERT INTO k (v) VALUES (?)", -1, &statement, nil) == SQLITE_OK else {
                throw SQLiteFailure()
            }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, value, -1, transient)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw SQLiteFailure()
            }
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT v FROM k ORDER BY v, id", -1, &statement, nil) == SQLITE_OK else {
            throw SQLiteFailure()
        }
        defer { sqlite3_finalize(statement) }
        var ordered: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            ordered.append(String(cString: sqlite3_column_text(statement, 0)))
        }
        return ordered
    }

    struct SQLiteFailure: Error {}
}
