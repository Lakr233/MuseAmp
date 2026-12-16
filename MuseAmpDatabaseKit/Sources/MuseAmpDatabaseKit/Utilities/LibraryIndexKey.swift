//
//  LibraryIndexKey.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// The letter a row is listed under in the section index, and the key that
/// sorts rows inside and across letters.
///
/// Like ``ArtistIdentity``, it takes no locale: Chinese is read with a fixed
/// zh-Hans tokenizer and folding uses no locale, so one text gives the same
/// key on every device.
public struct LibraryIndexKey: Sendable, Hashable {
    public enum Kind: Sendable {
        case title
        /// Applies the surname table: 曾 zeng, 单 shan, 解 xie, 仇 qiu, 区 ou,
        /// 查 zha, 尉迟 yuchi, 乐 yue, 盖 ge, 缪 miao, 冼 xian, 翟 zhai, 覃 qin.
        case artist
        case album
    }

    /// "A" … "Z", or "#" for digits and anything without a Latin reading.
    public let letter: String
    /// Compare with `<` or SQLite's binary order; both give (letter, Latin
    /// reading, identity-folded original), with "#" last. The form is
    /// `rank + U+0001 + reading + U+0001 + tiebreak`, where rank is the
    /// letter or "~" for "#", and the whole key is NFC.
    public let sortKey: String

    /// Bumped when the keys this type produces change, so stored keys are
    /// computed again.
    /// 2: 噁 simplifies to 恶 (``ChineseVariantSupplement``).
    public static let algorithmVersion: Int = 2

    /// The key of `text`.
    ///
    /// 1. Full width becomes half width (NFKC, then NFC); leading brackets,
    ///    quotes and punctuation are dropped. Nothing left means "#".
    /// 2. A leading English "The", "A" or "An" is dropped when another word
    ///    follows.
    /// 3. The first character decides the letter: Chinese by word-aware
    ///    pinyin, kana by romaji, Hangul romanized, Latin without accents
    ///    (É to E, Ø to O, Æ to A, ß to S), other scripts transliterated.
    ///    Digits and characters without a Latin reading give "#".
    /// 4. For `.artist`, a name of two or three Han characters starting
    ///    with a listed surname, or starting with 尉迟, uses the surname's
    ///    reading.
    public static func make(_ text: String, kind: Kind) -> LibraryIndexKey {
        let cleaned = droppingLeadingArticle(droppingLeadingPunctuation(TextScript.compatibilityComposed(text)))
        let reading = LatinReading(cleaned, kind: kind)
        let rank = reading.letter == "#" ? "~" : reading.letter
        let sortKey = rank + "\u{1}" + reading.text + "\u{1}" + ArtistIdentity.fold(text)
        return LibraryIndexKey(letter: reading.letter, sortKey: sortKey.precomposedStringWithCanonicalMapping)
    }
}

// MARK: - Cleaning

private extension LibraryIndexKey {
    static func droppingLeadingPunctuation(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let start = scalars.firstIndex(where: { !isLeadingNoise($0) }) else {
            return ""
        }
        return String(scalars[start...])
    }

    static func isLeadingNoise(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isWhitespace || TextScript.isInvisible(scalar) {
            return true
        }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation, .control, .format:
            return true
        default:
            return false
        }
    }

    static func droppingLeadingArticle(_ text: String) -> String {
        let characters = Array(text.prefix(4))
        for article in ["the", "an", "a"] {
            guard characters.count > article.count,
                  characters[article.count].isWhitespace,
                  String(characters[..<article.count]).lowercased() == article
            else {
                continue
            }
            let rest = droppingLeadingPunctuation(String(text.dropFirst(article.count)))
            return rest.isEmpty ? text : rest
        }
        return text
    }
}

// MARK: - Reading

/// The Latin reading of cleaned text, and the letter its first character
/// gives. The reading keeps only lowercase ASCII letters and digits, so the
/// way the tokenizer groups words (周杰伦 as two words, 周杰倫 as three)
/// does not change the order.
private struct LatinReading {
    let letter: String
    let text: String

    init(_ cleaned: String, kind: LibraryIndexKey.Kind) {
        guard let first = cleaned.unicodeScalars.first else {
            letter = "#"
            text = ""
            return
        }
        if cleaned.unicodeScalars.allSatisfy(\.isASCII) {
            letter = Self.letter(ofASCII: first)
            text = Self.normalize(cleaned)
            return
        }
        if kind == .artist, let surname = Self.surname(in: cleaned) {
            let tokens = PinyinTokenizerPool.shared.transcribe(String(cleaned.dropFirst(surname.length)))
            letter = surname.reading.unicodeScalars.first.map(Self.letter(ofASCII:)) ?? "#"
            text = Self.normalize(([surname.reading] + tokens.map(\.reading)).joined())
            return
        }
        let tokens = PinyinTokenizerPool.shared.transcribe(cleaned)
        text = Self.normalize(tokens.map(\.reading).joined())
        if first.isASCII {
            letter = Self.letter(ofASCII: first)
        } else if let token = tokens.first, token.startsAtBeginning,
                  let head = Self.normalize(token.reading).unicodeScalars.first
        {
            letter = Self.letter(ofASCII: head)
        } else {
            // No token covers the first character ("÷", emoji).
            letter = "#"
        }
    }

    static func letter(ofASCII scalar: Unicode.Scalar) -> String {
        switch scalar.value {
        case 65 ... 90: String(scalar)
        case 97 ... 122: String(scalar).uppercased()
        default: "#"
        }
    }

    /// Folds to lowercase ASCII and keeps only letters and digits.
    static func normalize(_ text: String) -> String {
        let folded = text.unicodeScalars.allSatisfy(\.isASCII)
            ? text
            : text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var result = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            switch scalar.value {
            case 48 ... 57, 97 ... 122:
                result.append(scalar)
            case 65 ... 90:
                result.append(Unicode.Scalar(scalar.value + 32) ?? scalar)
            default:
                if let letters = latinLetters[scalar] {
                    result.append(contentsOf: letters.unicodeScalars)
                }
            }
        }
        return String(result)
    }

    /// Latin letters that diacritic folding leaves alone.
    static let latinLetters: [Unicode.Scalar: String] = [
        "æ": "ae", "Æ": "ae", "ø": "o", "Ø": "o", "ß": "ss", "ẞ": "ss", "œ": "oe", "Œ": "oe",
        "ł": "l", "Ł": "l", "đ": "d", "Đ": "d", "ð": "d", "Ð": "d", "þ": "th", "Þ": "th",
        "ı": "i", "ħ": "h", "Ħ": "h", "ŧ": "t", "Ŧ": "t", "ŋ": "n", "Ŋ": "n", "ĸ": "k", "ſ": "s",
    ]

    static let singleSurnames: [Unicode.Scalar: String] = [
        "曾": "zeng", "单": "shan", "解": "xie", "仇": "qiu", "区": "ou", "查": "zha",
        "乐": "yue", "盖": "ge", "缪": "miao", "冼": "xian", "翟": "zhai", "覃": "qin",
    ]

    /// The surname reading and its length in characters, when `text` is a
    /// Chinese name that starts with a surname from the table.
    static func surname(in text: String) -> (reading: String, length: Int)? {
        let characters = Array(text.prefix(4))
        guard characters.count >= 2,
              characters.allSatisfy({ $0.unicodeScalars.allSatisfy(TextScript.isHan) })
        else {
            return nil
        }
        let simplifiedHead = ChineseVariantSupplement.simplify(String(characters[0 ... 1]))
        if simplifiedHead == "尉迟", characters.count >= 3 {
            return ("yuchi", 2)
        }
        guard text.count <= 3,
              let first = simplifiedHead.unicodeScalars.first,
              let reading = singleSurnames[first]
        else {
            return nil
        }
        return (reading, 1)
    }
}

// MARK: - Tokenizer

/// Reuses zh-Hans word tokenizers: creating one costs about 0.1 ms, which
/// is most of the time a key takes. Each tokenizer is used by one thread at
/// a time.
private final class PinyinTokenizerPool: @unchecked Sendable {
    struct Token {
        let reading: String
        let startsAtBeginning: Bool
    }

    static let shared = PinyinTokenizerPool()

    private let lock = NSLock()
    private var idle: [CFStringTokenizer] = []
    private let locale = Locale(identifier: "zh-Hans") as CFLocale

    /// Word tokens of `text` with their Latin transcription: pinyin for
    /// Chinese, romaji for kana, romanization for Hangul, the token itself
    /// for Latin. Tokens the tokenizer cannot transcribe go through ICU
    /// `Any-Latin`.
    func transcribe(_ text: String) -> [Token] {
        guard !text.isEmpty else {
            return []
        }
        guard let tokenizer = checkOut() else {
            return [Token(reading: Self.anyLatin(text), startsAtBeginning: true)]
        }
        defer { checkIn(tokenizer) }
        let string = text as CFString
        CFStringTokenizerSetString(tokenizer, string, CFRange(location: 0, length: CFStringGetLength(string)))
        var tokens: [Token] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let transcription = CFStringTokenizerCopyCurrentTokenAttribute(
                tokenizer,
                kCFStringTokenizerAttributeLatinTranscription,
            ) as? String
            let reading = transcription ?? Self.anyLatin(
                (text as NSString).substring(with: NSRange(location: range.location, length: range.length)),
            )
            tokens.append(Token(reading: reading, startsAtBeginning: range.location == 0))
        }
        CFStringTokenizerSetString(tokenizer, "" as CFString, CFRange(location: 0, length: 0))
        return tokens
    }

    private func checkOut() -> CFStringTokenizer? {
        lock.lock()
        let reused = idle.popLast()
        lock.unlock()
        if let reused {
            return reused
        }
        return CFStringTokenizerCreate(
            nil,
            "" as CFString,
            CFRange(location: 0, length: 0),
            kCFStringTokenizerUnitWord,
            locale,
        )
    }

    private func checkIn(_ tokenizer: CFStringTokenizer) {
        lock.lock()
        if idle.count < 4 {
            idle.append(tokenizer)
        }
        lock.unlock()
    }

    private static func anyLatin(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Any-Latin" as CFString, false)
        return mutable as String
    }
}
