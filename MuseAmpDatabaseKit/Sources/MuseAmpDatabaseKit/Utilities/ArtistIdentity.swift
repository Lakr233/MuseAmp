//
//  ArtistIdentity.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Decides when two artist names are the same artist.
///
/// The key is for comparison and storage only and is never shown: it turns
/// 乾隆 into 干隆. It takes no locale and never reads the device language, so
/// one name gives the same key on every device.
public enum ArtistIdentity {
    /// The identity key of `name`.
    ///
    /// Equal for 周杰倫/周杰伦, Beyoncé/beyonce, ＡＢＣ/abc, "G.E.M. 邓紫棋"/"G.E.M.邓紫棋",
    /// Guns N’ Roses/Guns N' Roses. Different for バンド/ハント, P!nk/Pink, The Band/TheBand.
    /// Returns "" for empty text and for stored placeholders ("Unknown Artist", "未知艺人", "未知藝人").
    ///
    /// Steps: typographic quotes and middle dots unified, zero-width
    /// characters dropped; compatibility normalization (NFKC, then
    /// composition), which also turns full width into half width;
    /// Traditional to Simplified with
    /// ``ChineseVariantSupplement/simplify(_:)``; case, diacritic and width
    /// folding without a locale; whitespace runs collapsed, trimmed, and
    /// removed next to Chinese, Japanese or Korean; canonical composition
    /// (NFC). The NFC step makes the key byte-equal wherever Swift's `==`
    /// would call two keys equal, so SQLite comparisons agree with Swift.
    public static func key(for name: String) -> String {
        let folded = fold(name)
        return placeholderKeys.contains(folded) ? "" : folded
    }

    /// `.unknown` for "", `.compilation` for the key of a compilation label
    /// (Various Artists, Various, VA, V.A., 群星, 华语群星, 合辑, 合輯,
    /// オムニバス, and the kit's "Various Artists" in every catalog
    /// language), `.artist` for anything else.
    public static func kind(forKey key: String) -> ArtistKind {
        if key.isEmpty {
            return .unknown
        }
        return compilationKeys.contains(key) ? .compilation : .artist
    }

    /// True when `name` names no artist: empty or blank text, or a stored
    /// placeholder. The same as `key(for: name).isEmpty`. Display code maps
    /// such names to its localized "Unknown Artist".
    public static func isUnknownPlaceholder(_ name: String) -> Bool {
        key(for: name).isEmpty
    }
}

extension ArtistIdentity {
    /// The folding steps of ``key(for:)`` without the placeholder rule.
    /// ``LibraryIndexKey`` uses it as the tiebreak of its sort key.
    static func fold(_ text: String) -> String {
        let unified = unifyPunctuation(text)
        let simplified = ChineseVariantSupplement.simplify(TextScript.compatibilityComposed(unified))
        let folded = simplified.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return collapseWhitespace(folded).precomposedStringWithCanonicalMapping
    }

    static let placeholderKeys: Set<String> = Set(
        ["Unknown Artist", "未知艺人", "未知藝人"].map(fold),
    )

    static let compilationKeys: Set<String> = {
        var labels = ["Various Artists", "Various", "VA", "V.A.", "群星", "华语群星", "合辑", "合輯", "オムニバス"]
        for localization in Bundle.module.localizations {
            guard let path = Bundle.module.path(forResource: localization, ofType: "lproj"),
                  let bundle = Bundle(path: path)
            else {
                continue
            }
            labels.append(bundle.localizedString(forKey: "Various Artists", value: nil, table: nil))
        }
        return Set(labels.map(fold).filter { !$0.isEmpty })
    }()
}

private extension ArtistIdentity {
    /// Runs before NFKC, which would turn the acute accent U+00B4 into a space
    /// and a combining mark. Also drops control characters, zero-width
    /// characters and variation selectors.
    static func unifyPunctuation(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x2019, 0x2018, 0x02BC, 0x2032, 0x00B4, 0x0060, 0xFF07, 0xFF40:
                result.append("'")
            case 0x30FB, 0x00B7, 0x2022, 0x2027, 0xFF65:
                result.append("\u{00B7}")
            case 0x0009, 0x000A, 0x000D:
                result.append(" ")
            default:
                if scalar.properties.generalCategory == .control || TextScript.isInvisible(scalar) {
                    continue
                }
                result.append(scalar)
            }
        }
        return String(result)
    }

    /// Collapses whitespace runs to one space, trims both ends, and drops a
    /// space when either neighbour is Chinese, Japanese or Korean.
    static func collapseWhitespace(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var pendingSpace = false
        var last: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                pendingSpace = last != nil
                continue
            }
            if pendingSpace, let last, !TextScript.isCJK(last), !TextScript.isCJK(scalar) {
                result.append(" ")
            }
            pendingSpace = false
            result.append(scalar)
            last = scalar
        }
        return String(result)
    }
}
