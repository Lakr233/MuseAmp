//
//  TextScript.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Script tests by code point range. Used by the key builders, which must not
/// depend on the device language.
enum TextScript {
    /// CJK Unified Ideographs, their extensions and the compatibility blocks.
    static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xF900 ... 0xFAFF, 0x20000 ... 0x323AF:
            true
        default:
            false
        }
    }

    /// Hiragana, Katakana (with the combining voicing marks and the
    /// prolonged sound mark) and the phonetic extensions.
    static func isKana(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040 ... 0x30FF, 0x31F0 ... 0x31FF, 0xFF66 ... 0xFF9F:
            true
        default:
            false
        }
    }

    /// Hangul syllables and jamo.
    static func isHangul(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100 ... 0x11FF, 0x3130 ... 0x318F, 0xA960 ... 0xA97F, 0xAC00 ... 0xD7AF, 0xD7B0 ... 0xD7FF:
            true
        default:
            false
        }
    }

    /// Scripts written without spaces between words: Chinese, Japanese,
    /// Korean.
    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        isHan(scalar) || isKana(scalar) || isHangul(scalar)
    }

    static func containsCJK(_ text: some StringProtocol) -> Bool {
        text.unicodeScalars.contains(where: isCJK)
    }

    /// Compatibility normalization (NFKC), which also turns full width into
    /// half width, followed by canonical composition: Foundation's NFKC
    /// leaves half-width voiced kana such as ｶﾞ as カ + U+3099.
    static func compatibilityComposed(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.precomposedStringWithCanonicalMapping
    }

    /// Zero-width characters and variation selectors, which change nothing
    /// a reader sees.
    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200B ... 0x200D, 0x2060, 0xFEFF, 0xFE00 ... 0xFE0F, 0xE0100 ... 0xE01EF:
            true
        default:
            false
        }
    }
}
