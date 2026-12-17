//
//  ArtistIdentityTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit
import Testing

struct ArtistIdentityTests {
    /// Keys are compared by UTF-8 bytes, the way SQLite compares them.
    private func bytes(_ name: String) -> [UInt8] {
        Array(ArtistIdentity.key(for: name).utf8)
    }

    @Test(arguments: [
        ("周杰倫", "周杰伦"),
        ("Beyoncé", "beyonce"),
        ("ＡＢＣ", "abc"),
        ("G.E.M. 邓紫棋", "G.E.M.邓紫棋"),
        ("Guns N’ Roses", "Guns N' Roses"),
        ("Guns N´ Roses", "Guns N' Roses"),
        ("Guns N‘ Roses", "Guns N' Roses"),
        ("ポルノ・グラフィティ", "ポルノ･グラフィティ"),
        ("  The   Band ", "the band"),
        ("Sigur\u{200B} Rós", "Sigur Ros"),
        ("五月天\u{3000}阿信", "五月天阿信"),
    ])
    func `names that differ only in spelling share one key`(first: String, second: String) {
        #expect(bytes(first) == bytes(second))
        #expect(!ArtistIdentity.key(for: first).isEmpty)
    }

    @Test(arguments: [
        ("バンド", "ハント"),
        ("P!nk", "Pink"),
        ("The Band", "TheBand"),
        ("The Beatles", "Beatles"),
        ("Jay Chou", "周杰伦"),
    ])
    func `different names keep different keys`(first: String, second: String) {
        #expect(bytes(first) != bytes(second))
    }

    @Test
    func `half-width kana and decomposed input give the same bytes as composed kana`() {
        // NFKC and folding leave ガ as カ + U+3099. Without the final NFC step
        // Swift calls the keys equal while SQLite sees different bytes.
        let composed = bytes("ガンダム")
        #expect(bytes("ｶﾞﾝﾀﾞﾑ") == composed)
        #expect(bytes("ガンダム".decomposedStringWithCanonicalMapping) == composed)
        #expect(bytes("がんだむ") != composed)
        let key = ArtistIdentity.key(for: "ｶﾞﾝﾀﾞﾑ")
        #expect(key.unicodeScalars.map(\.value) == [0x30AC, 0x30F3, 0x30C0, 0x30E0])
    }

    @Test
    func `keys match fixed bytes, independent of the device language`() {
        // A locale-aware fold would give "ı" for "I" on a Turkish device.
        #expect(ArtistIdentity.key(for: "IVY") == "ivy")
        #expect(ArtistIdentity.key(for: "İnci") == "inci")
        #expect(ArtistIdentity.key(for: "乾隆") == "干隆")
        #expect(ArtistIdentity.key(for: "G.E.M. 鄧紫棋") == "g.e.m.邓紫棋")
        #expect(ArtistIdentity.key(for: "Mötley Crüe") == "motley crue")
        #expect("IVY".folding(options: [.caseInsensitive], locale: Locale(identifier: "tr")) != "ivy")
    }

    @Test(arguments: ["", "   ", "\u{200B}", "Unknown Artist", "unknown artist", "UNKNOWN  ARTIST", "未知艺人", "未知藝人"])
    func `empty text and placeholders have no key`(name: String) {
        #expect(ArtistIdentity.key(for: name) == "")
        #expect(ArtistIdentity.isUnknownPlaceholder(name))
        #expect(ArtistIdentity.kind(forKey: ArtistIdentity.key(for: name)) == .unknown)
    }

    @Test
    func `real names are not placeholders`() {
        #expect(!ArtistIdentity.isUnknownPlaceholder("Unknown Mortal Orchestra"))
        #expect(!ArtistIdentity.isUnknownPlaceholder("未知"))
        #expect(!ArtistIdentity.isUnknownPlaceholder("Various Artists"))
    }

    @Test(arguments: ["Various Artists", "various artists", "Various", "VA", "V.A.", "群星", "华语群星", "合辑", "合輯", "オムニバス", "ＶＡ"])
    func `compilation labels are compilations`(label: String) {
        let key = ArtistIdentity.key(for: label)
        #expect(!key.isEmpty)
        #expect(ArtistIdentity.kind(forKey: key) == .compilation)
    }

    @Test
    func `the kit's own Various Artists label is a compilation in the current language`() {
        let key = ArtistIdentity.key(for: AlbumArtistResolver.variousArtistsName)
        #expect(ArtistIdentity.kind(forKey: key) == .compilation)
    }

    @Test(arguments: ["周杰伦", "Eminem", "Various Artists Tribute Band", "V", "AC/DC"])
    func `other names are artists`(name: String) {
        #expect(ArtistIdentity.kind(forKey: ArtistIdentity.key(for: name)) == .artist)
    }

    @Test
    func `a compilation key stays the folded label`() {
        #expect(ArtistIdentity.key(for: "Various Artists") == "various artists")
        #expect(ArtistIdentity.key(for: "合輯") == ArtistIdentity.key(for: "合辑"))
        #expect(ArtistIdentity.key(for: "V.A.") != ArtistIdentity.key(for: "VA"))
    }
}

struct ChineseVariantSupplementTests {
    @Test
    func `every supplement variant folds to its Simplified form`() {
        #expect(ChineseVariantSupplement.simplifiedByVariant.count == 28)
        for (variant, simplified) in ChineseVariantSupplement.simplifiedByVariant {
            #expect(simplified.value <= 0xFFFF)
            #expect(ChineseVariantSupplement.simplified(variant) == simplified)
            #expect(ChineseVariantSupplement.simplify(String(variant)) == String(simplified))
        }
        #expect(ChineseVariantSupplement.simplify("妳是我的花朵") == "你是我的花朵")
    }

    /// ICU gives 噁 the form 𫫇 outside the BMP, which Simplified text writes
    /// 恶; either spelling and the names in it must meet.
    @Test(arguments: ["噁心", "\u{2BAC7}心"])
    func `a form outside the BMP that Simplified text does not use meets the BMP form`(text: String) {
        #expect(ChineseVariantSupplement.simplify(text) == "恶心")
        #expect(ArtistIdentity.key(for: "\(text)樂隊") == ArtistIdentity.key(for: "恶心乐队"))
    }

    @Test
    func `Traditional text becomes Simplified one character at a time`() {
        #expect(ChineseVariantSupplement.simplify("後來的我們") == "后来的我们")
        #expect(ChineseVariantSupplement.simplify("周杰倫 Live") == "周杰伦 Live")
        let text = "頭髮亂了 發展 藝人 乾隆"
        let perCharacter = text.map { ChineseVariantSupplement.simplify(String($0)) }.joined()
        #expect(ChineseVariantSupplement.simplify(text) == perCharacter)
    }

    @Test
    func `text without Han characters is returned unchanged`() {
        for text in ["", "Beyoncé", "あいみょん", "김광석", "ＡＢＣ"] {
            #expect(ChineseVariantSupplement.simplify(text) == text)
        }
        #expect(ChineseVariantSupplement.simplified("A") == "A")
    }

    @Test
    func `conversion never changes the number of scalars`() {
        let text = "僤勣㠣周杰倫後來"
        #expect(ChineseVariantSupplement.simplify(text).unicodeScalars.count == text.unicodeScalars.count)
    }
}
