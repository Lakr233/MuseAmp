import Foundation
import MuseAmpDatabaseKit

/// One folded UTF-16 unit for every UTF-16 unit, so that most text folds with
/// a table lookup per unit. Built once, on whichever thread first reads
/// ``values`` (50 to 100 ms on a Mac), so read it off the main actor first.
///
/// A value is either a folded unit or one of three markers:
/// - ``drop``: the unit is removed (apostrophes, invisible format characters).
/// - ``separator``: the unit separates words (whitespace, punctuation).
/// - ``complex``: the unit folds to more than one unit, or joins a neighbour
///   into one composed character. ``SearchTextFolder`` folds the whole
///   composed character instead.
///
/// Han characters are folded to Simplified Chinese one character at a time
/// with ``ChineseVariantSupplement``. Those that it maps to a character
/// outside the Basic Multilingual Plane keep their own form, because one
/// UTF-16 unit cannot hold the result; that Simplified form folds to them
/// instead (``supplementaryFolds``), so both spellings still find each other.
/// A supplement key outside the BMP (𫫇) folds like its value (恶).
nonisolated enum SearchCharacterTable {
    static let drop: UInt16 = 0
    static let complex: UInt16 = 1
    static let separator: UInt16 = 0x20

    /// 65,536 entries, indexed by UTF-16 unit.
    static var values: [UInt16] {
        tables.values
    }

    /// Simplified characters outside the BMP, mapped to the BMP Traditional
    /// character whose ICU Simplified form they are (僤 for 𫢸). Folding
    /// writes that unit in their place.
    static var supplementaryFolds: [UInt32: UInt16] {
        tables.supplementaryFolds
    }

    private static let tables = build()

    /// Scripts written without spaces between words, plus surrogates (emoji
    /// and rare Han characters). A separator next to one of these is dropped,
    /// and a change between these and other text starts a word.
    @inline(__always)
    static func isUnspaced(_ unit: UInt16) -> Bool {
        if unit < 0x0E00 {
            return false // Latin, Greek, Cyrillic, Arabic, Indic and the rest
        }
        switch unit {
        case 0x0E00 ... 0x0EFF, // Thai, Lao
             0x1000 ... 0x109F, // Myanmar
             0x1100 ... 0x11FF, // Hangul jamo
             0x1780 ... 0x17FF, // Khmer
             0x3005 ... 0x3007, // 々 〆 〇
             0x3040 ... 0x30FF, // kana
             0x3100 ... 0x312F, // Bopomofo
             0x3130 ... 0x318F, // Hangul compatibility jamo
             0x31A0 ... 0x31BF, // Bopomofo extended
             0x31F0 ... 0x31FF, // kana extension
             0x3400 ... 0x4DBF, // Han extension A
             0x4E00 ... 0x9FFF, // Han
             0xA960 ... 0xA97F, // Hangul jamo extended A
             0xAC00 ... 0xD7FF, // Hangul syllables, jamo extended B
             0xD800 ... 0xDFFF, // surrogates
             0xF900 ... 0xFAFF, // Han compatibility
             0xFF66 ... 0xFF9F: // half-width kana
            return true
        default:
            return false
        }
    }

    /// Folds one composed character the way the table folds single units:
    /// compatibility forms, then canonical composition (Foundation leaves
    /// half-width ｶﾞ decomposed after compatibility mapping alone), then case,
    /// diacritics and width.
    static func baseFold(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Conjoining jamo mapped to the compatibility jamo that folds to them,
    /// where one exists.
    static let compatibilityJamo: [UInt16: UInt16] = {
        var map: [UInt16: UInt16] = [:]
        for unit in UInt16(0x3131) ... 0x318E {
            let folded = Array(String(utf16CodeUnits: [unit], count: 1).precomposedStringWithCompatibilityMapping.utf16)
            if folded.count == 1, isJamo(folded[0]), map[folded[0]] == nil {
                map[folded[0]] = unit
            }
        }
        return map
    }()

    /// Conjoining Hangul jamo, which compose with each other.
    @inline(__always)
    static func isJamo(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x1100 ... 0x11FF, 0xA960 ... 0xA97F, 0xD7B0 ... 0xD7FF:
            true
        default:
            false
        }
    }

    /// A scalar that a grapheme cluster joins to the character before it
    /// (combining marks, joiners, spacing marks) or after it (prepended
    /// marks), measured with the platform's own cluster rules. Hangul jamo
    /// join each other, so they are always folded as whole characters.
    static func joinsNeighbour(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value <= 0xFFFF, isJamo(UInt16(scalar.value)) {
            return true
        }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .decimalNumber, .letterNumber, .otherNumber,
             .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
             .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .otherSymbol,
             .spaceSeparator, .lineSeparator, .paragraphSeparator, .control:
            // No grapheme cluster rule joins these; skips the probe below
            // for most of the table. SearchTextFolderTests checks every unit.
            return false
        default:
            break
        }
        var afterLetter = String.UnicodeScalarView()
        afterLetter.append("a")
        afterLetter.append(scalar)
        if String(afterLetter).count == 1 {
            return true
        }
        var beforeLetter = String.UnicodeScalarView()
        beforeLetter.append(scalar)
        beforeLetter.append("a")
        return String(beforeLetter).count == 1
    }

    /// Format characters that change nothing a reader sees and are dropped
    /// even when they arrive inside a composed character: zero-width
    /// characters, variation selectors, emoji skin tone modifiers and tags.
    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200B ... 0x200F, 0x202A ... 0x202E, 0x2060 ... 0x206F, 0xFE00 ... 0xFE0F, 0xFEFF,
             0x1F3FB ... 0x1F3FF, 0xE0000 ... 0xE007F, 0xE0100 ... 0xE01EF:
            true
        default:
            false
        }
    }
}

private nonisolated extension SearchCharacterTable {
    /// Apostrophes are removed so that "dont" finds "Don’t".
    static let apostrophes: Set<UInt32> = [0x27, 0x60, 0xB4, 0x2BC, 0x2018, 0x2019, 0x2032, 0xFF07, 0xFF40]

    /// Symbols that read as separators in titles.
    static let separatorSymbols: Set<UInt32> = [0x7C, 0x7E, 0xFF5C, 0xFF5E]

    struct Tables {
        var values: [UInt16]
        var supplementaryFolds: [UInt32: UInt16]
    }

    static func build() -> Tables {
        var table = [UInt16](repeating: complex, count: 0x10000)
        var hanCandidates: [UInt16] = []

        for unit in 0 ..< 0x10000 {
            switch unit {
            case 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF:
                // Unified ideographs: no compatibility form, case or
                // diacritic, and never part of a longer cluster.
                table[unit] = UInt16(unit)
                hanCandidates.append(UInt16(unit))
                continue
            case 0xAC00 ... 0xD7A3:
                table[unit] = UInt16(unit) // precomposed Hangul syllables
                continue
            default:
                break
            }
            guard let scalar = Unicode.Scalar(UInt32(unit)) else {
                continue // surrogates stay complex
            }
            if joinsNeighbour(scalar) {
                continue
            }
            switch classify(scalar) {
            case .drop:
                table[unit] = drop
            case .separator:
                table[unit] = separator
            case .raw:
                table[unit] = UInt16(unit)
            case .fold:
                table[unit] = foldedValue(of: scalar)
                if isHan(scalar) {
                    hanCandidates.append(UInt16(unit))
                }
            }
        }

        let supplementaryFolds = applySimplifiedChinese(to: &table, units: hanCandidates)
        applyKatakana(to: &table)
        resolveChains(in: &table)
        return Tables(values: table, supplementaryFolds: supplementaryFolds)
    }

    enum Kind {
        case drop
        case separator
        case raw
        case fold
    }

    static func classify(_ scalar: Unicode.Scalar) -> Kind {
        if apostrophes.contains(scalar.value) || isInvisible(scalar) {
            return .drop
        }
        if separatorSymbols.contains(scalar.value) {
            return .separator
        }
        switch scalar.properties.generalCategory {
        case .control, .spaceSeparator, .lineSeparator, .paragraphSeparator:
            return .separator
        case .format:
            return .drop
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation:
            return .separator
        case .privateUse, .unassigned, .surrogate:
            return .raw
        default:
            return .fold
        }
    }

    static func foldedValue(of scalar: Unicode.Scalar) -> UInt16 {
        let folded = baseFold(String(scalar))
        let units = Array(folded.utf16)
        switch units.count {
        case 0:
            return drop
        case 1:
            guard let foldedScalar = Unicode.Scalar(UInt32(units[0])) else {
                return complex
            }
            if foldedScalar == scalar {
                return units[0]
            }
            if joinsNeighbour(foldedScalar) {
                // The same as a composed character's fold: conjoining jamo
                // (from compatibility and half-width jamo) become
                // compatibility jamo, other joining marks are dropped.
                return compatibilityJamo[units[0]] ?? drop
            }
            switch classify(foldedScalar) {
            case .drop: return drop
            case .separator: return separator
            case .raw, .fold: return units[0]
            }
        default:
            return complex
        }
    }

    static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xF900 ... 0xFAFF:
            true
        default:
            false
        }
    }

    /// One transform for all Han characters, separated by line breaks so that
    /// ICU sees each character on its own (the same result as one call per
    /// character, in a tenth of the time).
    ///
    /// A character that ICU maps outside the BMP keeps its own form, and that
    /// Simplified form is returned mapped back to it. Two that share one
    /// Simplified form (蒍 and 蔿) fold to the lower of the two.
    static func applySimplifiedChinese(to table: inout [UInt16], units: [UInt16]) -> [UInt32: UInt16] {
        let folded = units.map { table[Int($0)] }
        let source = folded
            .map { String(utf16CodeUnits: [$0], count: 1) }
            .joined(separator: "\n")
        let converted = ChineseVariantSupplement.simplify(source).components(separatedBy: "\n")
        guard converted.count == units.count else {
            assertionFailure("Han conversion changed the line count")
            return [:]
        }
        var supplementarySources: [UInt32: [Int]] = [:]
        for (index, unit) in units.enumerated() {
            let result = Array(converted[index].utf16)
            if result.count == 1 {
                table[Int(unit)] = result[0]
            } else if let scalar = converted[index].unicodeScalars.first,
                      converted[index].unicodeScalars.count == 1, scalar.value > 0xFFFF
            {
                supplementarySources[scalar.value, default: []].append(index)
            }
        }
        var supplementaryFolds: [UInt32: UInt16] = [:]
        for (scalar, indices) in supplementarySources {
            guard let canonical = indices.map({ folded[$0] }).min() else {
                continue
            }
            for index in indices {
                table[Int(units[index])] = canonical
            }
            supplementaryFolds[scalar] = canonical
        }
        for (variant, simplified) in ChineseVariantSupplement.simplifiedByVariant where variant.value > 0xFFFF {
            supplementaryFolds[variant.value] = table[Int(simplified.value)]
        }
        return supplementaryFolds
    }

    /// Hiragana folds to Katakana, so a query typed before conversion still
    /// matches.
    static func applyKatakana(to table: inout [UInt16]) {
        for unit in 0 ..< table.count {
            let value = table[unit]
            switch value {
            case 0x3041 ... 0x3096, 0x309D ... 0x309E:
                table[unit] = value + 0x60
            default:
                break
            }
        }
    }

    /// Folding a folded unit again must change nothing. Follows each value
    /// to the end of its chain (for example a compatibility ideograph whose
    /// canonical form is Traditional).
    static func resolveChains(in table: inout [UInt16]) {
        for unit in 0 ..< table.count {
            var value = table[unit]
            for _ in 0 ..< 4 {
                guard value > separator, Int(value) != unit else {
                    break
                }
                let next = table[Int(value)]
                if next == value || next == complex {
                    break // folded form is stable, or folds as a whole character
                }
                value = next
            }
            table[unit] = value
        }
    }
}
