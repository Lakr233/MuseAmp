//
//  ArtistCreditParserTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import Testing

struct ArtistCreditParserTests {
    /// The library of the LIBRARY_UI_DESIGN 5.1 prototype.
    private static let known: Set<String> = Set(
        [
            "Ariana Grande", "Nick Cave", "Eminem", "Rihanna", "周杰伦", "Simon",
            "Jay-Z", "Linkin Park", "The Weeknd", "Florence", "Young", "Tyler",
        ].map(ArtistIdentity.key(for:)),
    )

    private struct Expected: CustomStringConvertible {
        let role: ArtistCreditRole
        let name: String

        var description: String {
            "\(role):\(name)"
        }
    }

    private static func main(_ name: String) -> Expected {
        Expected(role: .main, name: name)
    }

    private static func guest(_ name: String) -> Expected {
        Expected(role: .guest, name: name)
    }

    private static func alsoOn(_ name: String) -> Expected {
        Expected(role: .alsoOn, name: name)
    }

    private func expect(
        _ text: String,
        _ expected: [Expected],
        explicitNames: [String]? = nil,
        known: Set<String> = Self.known,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) {
        let parse = ArtistCreditParser.parse(text, explicitNames: explicitNames, knownKeys: known)
        let actual = parse.credits.map { "\($0.role):\($0.name)" }
        #expect(actual == expected.map(\.description), "\(text)", sourceLocation: sourceLocation)
        for (index, credit) in parse.credits.enumerated() {
            #expect(credit.position == index, sourceLocation: sourceLocation)
            #expect(Array(credit.key.utf8) == Array(ArtistIdentity.key(for: credit.name).utf8), sourceLocation: sourceLocation)
        }
    }

    // MARK: LIBRARY_UI_DESIGN 5.1 table

    @Test
    func `CJK pieces split on any separator`() {
        expect("周杰伦 & 费玉清", [Self.main("周杰伦"), Self.main("费玉清")])
        expect("周杰伦/费玉清", [Self.main("周杰伦"), Self.main("费玉清")])
        expect("五月天,孙燕姿", [Self.main("五月天"), Self.main("孙燕姿")])
    }

    @Test
    func `feat makes a guest`() {
        expect("周杰伦 feat. 杨瑞代", [Self.main("周杰伦"), Self.guest("杨瑞代")])
    }

    @Test
    func `gap 1: ft with a dot needs no following space`() {
        expect("周杰伦 ft.杨瑞代", [Self.main("周杰伦"), Self.guest("杨瑞代")])
        expect("周杰伦ft.杨瑞代", [Self.main("周杰伦"), Self.guest("杨瑞代")])
        expect("Eminem ft.Rihanna", [Self.main("Eminem"), Self.guest("Rihanna")])
    }

    @Test
    func `bracketed guests keep their combined name and add known pieces`() {
        expect(
            "Eminem (feat. Rihanna & Nobody)",
            [Self.main("Eminem"), Self.alsoOn("Rihanna"), Self.guest("Rihanna & Nobody")],
        )
    }

    @Test
    func `known pieces split on unclear separators`() {
        expect("Eminem/Rihanna", [Self.main("Eminem"), Self.main("Rihanna")])
        expect("Jay-Z & Linkin Park", [Self.main("Jay-Z"), Self.main("Linkin Park")])
        expect("Rihanna x Eminem", [Self.main("Rihanna"), Self.main("Eminem")])
    }

    @Test
    func `partly known credits stay combined and appear on the known artist`() {
        expect("Ariana Grande & John Legend", [Self.main("Ariana Grande & John Legend"), Self.alsoOn("Ariana Grande")])
        expect("Nick Cave & The Bad Seeds", [Self.main("Nick Cave & The Bad Seeds"), Self.alsoOn("Nick Cave")])
        expect("Jay Chou/周杰伦", [Self.main("Jay Chou/周杰伦"), Self.alsoOn("周杰伦")])
    }

    @Test
    func `gap 2: Florence + The Machine also lands on an unrelated Florence`() {
        // Accepted: an extra song on a page is a smaller fault than a missing one.
        expect("Florence + The Machine", [Self.main("Florence + The Machine"), Self.alsoOn("Florence")])
    }

    @Test(arguments: [
        "Earth, Wind & Fire", "AC/DC", "Simon & Garfunkel", "Tyler, The Creator", "10,000 Maniacs",
        "Hall & Oates", "Belle and Sebastian", "Lil Nas X", "Left feature",
    ])
    func `these credits stay unchanged`(text: String) {
        expect(text, [Self.main(text)])
    }

    // MARK: Protected names

    @Test(arguments: ["simon & GARFUNKEL", "ＡＣ／ＤＣ", "ac/dc", "CROSBY, STILLS, NASH & YOUNG", "Ｔｙｌｅｒ, Ｔｈｅ Ｃｒｅａｔｏｒ", "チャゲ&飛鳥", "Chage And Aska"])
    func `protected names stay whole in other case and width`(text: String) {
        let pieces = ["simon", "garfunkel", "ac", "dc", "crosby", "stills", "nash", "young", "tyler", "the creator", "chage", "aska"]
        let known = Self.known.union(pieces.map(ArtistIdentity.key(for:)))
        let parse = ArtistCreditParser.parse(text, knownKeys: known)
        #expect(parse.credits.map(\.name) == [text])
        #expect(parse.credits.map(\.role) == [.main])
        #expect(!parse.isAmbiguous)
    }

    @Test
    func `a protected name inside a longer credit stays whole`() {
        expect("Simon & Garfunkel; Paul Simon", [Self.main("Simon & Garfunkel"), Self.main("Paul Simon")])
        expect("AC/DC feat. Rihanna", [Self.main("AC/DC"), Self.guest("Rihanna")])
    }

    // MARK: Separators

    @Test
    func `clear separators always split`() {
        let none: Set<String> = []
        expect("Alpha; Beta / Gamma vs. Delta", [Self.main("Alpha"), Self.main("Beta"), Self.main("Gamma"), Self.main("Delta")], known: none)
        expect("Alpha；Beta、Gamma × Delta", [Self.main("Alpha"), Self.main("Beta"), Self.main("Gamma"), Self.main("Delta")], known: none)
        expect("Alpha ／ Beta", [Self.main("Alpha"), Self.main("Beta")], known: none)
    }

    @Test
    func `separators need their spacing`() {
        let none: Set<String> = []
        expect("Alpha/Beta", [Self.main("Alpha/Beta")], known: none)
        expect("Alpha vs.Beta", [Self.main("Alpha vs.Beta")], known: none)
        expect("Alpha,Beta", [Self.main("Alpha,Beta")], known: none)
        expect("Xander", [Self.main("Xander")], known: none)
    }

    @Test
    func `featuring and bracket variants`() {
        expect("Eminem featuring Rihanna", [Self.main("Eminem"), Self.guest("Rihanna")])
        expect("Eminem [ft Rihanna]", [Self.main("Eminem"), Self.guest("Rihanna")])
        expect("周杰伦（feat. 杨瑞代）", [Self.main("周杰伦"), Self.guest("杨瑞代")])
        expect("Eminem Feat. Rihanna, Jay-Z", [Self.main("Eminem"), Self.guest("Rihanna"), Self.guest("Jay-Z")])
        expect("Little Feat", [Self.main("Little Feat")])
        expect("Ft. Lauderdale", [Self.main("Ft. Lauderdale")])
    }

    // MARK: Order of trust

    @Test
    func `explicit names win over the text`() {
        expect("周杰伦 & 费玉清", [Self.main("周杰伦"), Self.main("费玉清")], explicitNames: ["周杰伦", "费玉清"])
        expect("Nick Cave & The Bad Seeds", [Self.main("Nick Cave & The Bad Seeds")], explicitNames: ["Nick Cave & The Bad Seeds"])
        expect("Hall & Oates", [Self.main("Daryl Hall"), Self.main("John Oates")], explicitNames: ["Daryl Hall", " John Oates "])
        let parse = ArtistCreditParser.parse("Hall & Oates", explicitNames: ["Daryl Hall"], knownKeys: [])
        #expect(!parse.isAmbiguous)
        #expect(parse.wholeKey == ArtistIdentity.key(for: "Hall & Oates"))
    }

    @Test
    func `explicit names keep the guests named in the text`() {
        expect("Eminem feat. Rihanna", [Self.main("Eminem"), Self.guest("Rihanna")], explicitNames: ["Eminem"])
        expect("Eminem feat. Rihanna", [Self.main("Eminem"), Self.main("Rihanna")], explicitNames: ["Eminem", "Rihanna"])
    }

    @Test
    func `empty or placeholder explicit names fall back to the text`() {
        expect("Eminem/Rihanna", [Self.main("Eminem"), Self.main("Rihanna")], explicitNames: [])
        expect("Eminem/Rihanna", [Self.main("Eminem"), Self.main("Rihanna")], explicitNames: ["", "Unknown Artist"])
    }

    // MARK: Unknown artist, keys and flags

    @Test(arguments: ["", "  ", "Unknown Artist", "未知艺人", "未知藝人"])
    func `a credit that names nobody belongs to the unknown artist`(text: String) {
        let parse = ArtistCreditParser.parse(text, knownKeys: Self.known)
        #expect(parse.credits == [ArtistCredit(key: "", name: "", role: .main, position: 0)])
        #expect(parse.wholeKey == "")
        #expect(!parse.isAmbiguous)
    }

    @Test
    func `guests without a main artist keep the unknown artist as main`() {
        expect("Unknown Artist feat. Rihanna", [Self.main(""), Self.guest("Rihanna")])
    }

    @Test
    func `the same artist is credited once, with its strongest role`() {
        expect("周杰伦 & 周杰倫", [Self.main("周杰伦")])
        expect("Rihanna feat. Rihanna", [Self.main("Rihanna")])
        expect("Nick Cave & The Bad Seeds feat. Nick Cave", [Self.main("Nick Cave & The Bad Seeds"), Self.alsoOn("Nick Cave")])
    }

    @Test
    func `the whole key is the main part as one name`() {
        let byKey = { (text: String) in ArtistCreditParser.parse(text, knownKeys: Self.known).wholeKey }
        #expect(byKey("Eminem (feat. Rihanna & Nobody)") == ArtistIdentity.key(for: "Eminem"))
        #expect(byKey("周杰伦 ft.杨瑞代") == ArtistIdentity.key(for: "周杰伦"))
        #expect(byKey("周杰伦 & 费玉清") == ArtistIdentity.key(for: "周杰伦 & 费玉清"))
        #expect(byKey("Nick Cave & The Bad Seeds") == "nick cave & the bad seeds")
    }

    @Test
    func `only unclear separators mark a credit ambiguous`() {
        let flag = { (text: String) in ArtistCreditParser.parse(text, knownKeys: Self.known).isAmbiguous }
        #expect(flag("Hall & Oates"))
        #expect(flag("周杰伦 & 费玉清"))
        #expect(flag("Eminem (feat. Rihanna & Nobody)"))
        #expect(!flag("Eminem"))
        #expect(!flag("周杰伦 feat. 杨瑞代"))
        #expect(!flag("Alpha; Beta"))
        #expect(!flag("AC/DC"))
    }

    @Test
    func `an ambiguous credit splits once its pieces become known`() {
        let none: Set<String> = []
        expect("Hall & Oates", [Self.main("Hall & Oates")], known: none)
        let known = Set(["Hall", "Oates"].map(ArtistIdentity.key(for:)))
        expect("Hall & Oates", [Self.main("Hall"), Self.main("Oates")], known: known)
    }
}
