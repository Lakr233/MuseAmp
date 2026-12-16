//
//  ArtistCreditParser.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Splits an artist credit into the artists it names.
///
/// The rule behind it: never invent a name the library has not shown on its
/// own, and never hide a song from an artist the credit clearly names.
public enum ArtistCreditParser {
    /// Parses `text`, in this order of trust:
    ///
    /// 1. `explicitNames`, the source's own artist list (the server's
    ///    `artists[]`, a multi-value tag). When it holds any name, those
    ///    names are the main credits as given; the text then only adds the
    ///    guests named after `feat.`.
    /// 2. A protected name (AC/DC, Simon & Garfunkel, Tyler, The Creator, …),
    ///    compared by identity key, stays whole.
    /// 3. `feat.`, `ft.` (with or without a following space) or `featuring`,
    ///    with or without brackets: everything after is a guest.
    /// 4. Clear separators always split: `;` `；` `、` `×`, and `/` `／`
    ///    or `vs.` with spaces on both sides.
    /// 5. Unclear separators (`&` `＆` `+` `＋` `，`, `,` followed by a space
    ///    or next to Chinese, Japanese or Korean, `/` `／` without spaces,
    ///    ` and `, ` x `) split only when every piece contains Chinese,
    ///    Japanese or Korean, or every piece's key is in `knownKeys`.
    ///    Otherwise the credit stays whole and each known piece is added
    ///    with role `alsoOn`.
    ///
    /// - Parameters:
    ///   - text: The credit as stored, such as `artist_name`.
    ///   - explicitNames: The source's own artist list. Empty names and
    ///     placeholders are ignored.
    ///   - knownKeys: Identity keys of whole credits in the library (the
    ///     distinct `credit_key` and `album_credit_key` values). Server artist
    ///     names do not belong here.
    public static func parse(_ text: String, explicitNames: [String]? = nil, knownKeys: Set<String>) -> ArtistCreditParse {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = splitFeaturing(trimmed)
        let wholeKey = ArtistIdentity.key(for: parts.main)
        var builder = CreditListBuilder()
        var isAmbiguous = false

        let explicit = (explicitNames ?? []).compactMap { name -> CreditName? in
            let written = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = ArtistIdentity.key(for: written)
            return key.isEmpty ? nil : CreditName(key: key, name: written)
        }
        if explicit.isEmpty {
            let main = splitCredit(parts.main, key: wholeKey, knownKeys: knownKeys)
            isAmbiguous = main.isAmbiguous
            builder.add(main.names, role: .main)
            builder.add(main.alsoOn, role: .alsoOn)
        } else {
            builder.add(explicit, role: .main)
        }
        if let guestText = parts.guest {
            let guests = splitCredit(guestText, key: ArtistIdentity.key(for: guestText), knownKeys: knownKeys)
            isAmbiguous = isAmbiguous || guests.isAmbiguous
            builder.add(guests.alsoOn, role: .alsoOn)
            builder.add(guests.names, role: .guest)
        }
        return ArtistCreditParse(
            credits: builder.build(),
            wholeKey: wholeKey,
            isAmbiguous: isAmbiguous,
        )
    }
}

extension ArtistCreditParser {
    /// Whole credits that look split but are one act. Compared by identity
    /// key, so case and width do not matter.
    static let protectedKeys: Set<String> = Set(
        [
            "AC/DC",
            "Earth, Wind & Fire",
            "Simon & Garfunkel",
            "Tyler, The Creator",
            "Crosby, Stills & Nash",
            "Crosby, Stills, Nash & Young",
            "Emerson, Lake & Palmer",
            "Blood, Sweat & Tears",
            "Mumford & Sons",
            "チャゲ&飛鳥",
            "CHAGE and ASKA",
        ].map(ArtistIdentity.key(for:)),
    )
}

// MARK: - Splitting

private struct CreditName {
    let key: String
    let name: String
}

private struct CreditSplit {
    var names: [CreditName] = []
    var alsoOn: [CreditName] = []
    var isAmbiguous = false
}

/// Collects credits in role order and keeps each key once, with the first
/// role it was added with. Callers add main, then alsoOn, then guests.
private struct CreditListBuilder {
    private var main: [CreditName] = []
    private var alsoOn: [CreditName] = []
    private var guests: [CreditName] = []
    private var seen: Set<String> = []

    mutating func add(_ names: [CreditName], role: ArtistCreditRole) {
        for name in names where !name.key.isEmpty {
            guard seen.insert(name.key).inserted else {
                continue
            }
            switch role {
            case .main: main.append(name)
            case .alsoOn: alsoOn.append(name)
            case .guest: guests.append(name)
            }
        }
    }

    func build() -> [ArtistCredit] {
        // A credit that names no main artist still belongs to the unknown
        // artist, so its song stays reachable from the artists list.
        let mainNames = main.isEmpty ? [CreditName(key: "", name: "")] : main
        var credits: [ArtistCredit] = []
        for (names, role) in [(mainNames, ArtistCreditRole.main), (alsoOn, .alsoOn), (guests, .guest)] {
            for name in names {
                credits.append(ArtistCredit(key: name.key, name: name.name, role: role, position: credits.count))
            }
        }
        return credits
    }
}

private extension ArtistCreditParser {
    /// Splits one part of a credit (the main part or the guest part) by the
    /// protected list, clear separators and unclear separators. `wholeKey`
    /// is the identity key of `text`.
    static func splitCredit(_ text: String, key wholeKey: String, knownKeys: Set<String>) -> CreditSplit {
        var split = CreditSplit()
        guard !wholeKey.isEmpty else {
            return split
        }
        if protectedKeys.contains(wholeKey) {
            split.names.append(CreditName(key: wholeKey, name: text))
            return split
        }
        for piece in SeparatorScanner(text).split(clear: true) {
            let pieceKey = piece == text ? wholeKey : ArtistIdentity.key(for: piece)
            guard !pieceKey.isEmpty else {
                continue
            }
            let subpieces = protectedKeys.contains(pieceKey) ? [piece] : SeparatorScanner(piece).split(clear: false)
            guard subpieces.count > 1 else {
                split.names.append(CreditName(key: pieceKey, name: piece))
                continue
            }
            split.isAmbiguous = true
            let named = subpieces.compactMap { subpiece -> CreditName? in
                let key = ArtistIdentity.key(for: subpiece)
                return key.isEmpty ? nil : CreditName(key: key, name: subpiece)
            }
            let allCJK = subpieces.allSatisfy(TextScript.containsCJK)
            let allKnown = named.count == subpieces.count && named.allSatisfy { knownKeys.contains($0.key) }
            if allCJK || allKnown {
                split.names.append(contentsOf: named)
            } else {
                split.names.append(CreditName(key: pieceKey, name: piece))
                split.alsoOn.append(contentsOf: named.filter { knownKeys.contains($0.key) })
            }
        }
        return split
    }

    /// Separates the text before a `feat.` marker (main) from the text after
    /// it (guest). A bracketed marker takes the bracket's content as the
    /// guest, and the text around the brackets as the main part.
    static func splitFeaturing(_ text: String) -> (main: String, guest: String?) {
        let characters = Array(text)
        var index = 0
        while index < characters.count {
            if let match = bracketedMarker(in: characters, at: index) {
                let before = String(characters[..<index]).trimmingCharacters(in: .whitespaces)
                let after = String(characters[match.end...]).trimmingCharacters(in: .whitespaces)
                let guest = String(characters[match.guestStart ..< match.guestEnd]).trimmingCharacters(in: .whitespaces)
                let main = [before, after].filter { !$0.isEmpty }.joined(separator: " ")
                if !main.isEmpty, !guest.isEmpty {
                    return (main, guest)
                }
            } else if let markerEnd = bareMarker(in: characters, at: index) {
                let main = String(characters[..<index]).trimmingCharacters(in: .whitespaces)
                let guest = String(characters[markerEnd...]).trimmingCharacters(in: .whitespaces)
                if !main.isEmpty, !guest.isEmpty {
                    return (main, guest)
                }
            }
            index += 1
        }
        return (text, nil)
    }

    static let openingBrackets: Set<Character> = ["(", "[", "（", "【", "［"]
    static let closingBrackets: Set<Character> = [")", "]", "）", "】", "］"]

    /// `(feat. X)`, `[ft X]`, `（featuring X）`: an opening bracket, optional
    /// spaces, a marker, and the guest up to the closing bracket or the end.
    static func bracketedMarker(
        in characters: [Character],
        at index: Int,
    ) -> (guestStart: Int, guestEnd: Int, end: Int)? {
        guard openingBrackets.contains(characters[index]) else {
            return nil
        }
        var cursor = index + 1
        while cursor < characters.count, characters[cursor].isWhitespace {
            cursor += 1
        }
        // Inside brackets the marker is unambiguous, so the dot is optional.
        var guestStart: Int?
        for word in ["featuring", "feat", "ft"] where matchesLowercaseASCII(word, in: characters, at: cursor) {
            var end = cursor + word.count
            if end < characters.count, characters[end] == "." {
                end += 1
            } else if end < characters.count, !characters[end].isWhitespace {
                continue
            }
            guestStart = end
            break
        }
        guard let guestStart else {
            return nil
        }
        var guestEnd = guestStart
        while guestEnd < characters.count, !closingBrackets.contains(characters[guestEnd]) {
            guestEnd += 1
        }
        return (guestStart, guestEnd, min(guestEnd + 1, characters.count))
    }

    /// ` feat. X`, ` ft. X`, ` ft.X`, ` featuring X`, `周杰伦ft.X`: the marker
    /// follows a space or a CJK character and needs its dot (or, for
    /// `featuring`, a following space). Returns the index after the marker.
    static func bareMarker(in characters: [Character], at index: Int) -> Int? {
        guard index > 0 else {
            return nil
        }
        let previous = characters[index - 1]
        guard previous.isWhitespace || previous.unicodeScalars.contains(where: TextScript.isCJK) else {
            return nil
        }
        for word in ["feat.", "ft."] where matchesLowercaseASCII(word, in: characters, at: index) {
            return index + word.count
        }
        let featuring = "featuring"
        if matchesLowercaseASCII(featuring, in: characters, at: index),
           index + featuring.count < characters.count,
           characters[index + featuring.count].isWhitespace
        {
            return index + featuring.count
        }
        return nil
    }
}

// MARK: - Character helpers

/// Case-insensitive match of a lowercase ASCII `word` at `index`.
private func matchesLowercaseASCII(_ word: String, in characters: [Character], at index: Int) -> Bool {
    guard index >= 0, index + word.count <= characters.count else {
        return false
    }
    var cursor = index
    for expected in word.utf8 {
        guard let actual = characters[cursor].asciiValue else {
            return false
        }
        let lowered = (65 ... 90).contains(actual) ? actual + 32 : actual
        guard lowered == expected else {
            return false
        }
        cursor += 1
    }
    return true
}

/// Finds separators in one credit part and returns the trimmed, non-empty
/// pieces between them.
private struct SeparatorScanner {
    private let characters: [Character]

    init(_ text: String) {
        characters = Array(text)
    }

    /// `clear: true` splits on clear separators only; `clear: false` on
    /// unclear separators only.
    func split(clear: Bool) -> [String] {
        var pieces: [String] = []
        var pieceStart = 0
        var index = 0
        while index < characters.count {
            let length = clear ? clearSeparatorLength(at: index) : unclearSeparatorLength(at: index)
            if length > 0 {
                appendPiece(pieceStart ..< index, to: &pieces)
                index += length
                pieceStart = index
            } else {
                index += 1
            }
        }
        appendPiece(pieceStart ..< characters.count, to: &pieces)
        return pieces
    }

    private func appendPiece(_ range: Range<Int>, to pieces: inout [String]) {
        let piece = String(characters[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !piece.isEmpty {
            pieces.append(piece)
        }
    }

    private func clearSeparatorLength(at index: Int) -> Int {
        switch characters[index] {
        case ";", "；", "、", "×":
            return 1
        case "/", "／":
            return isSpace(index - 1) && isSpace(index + 1) ? 1 : 0
        default:
            break
        }
        if isSpace(index - 1), matchesWord("vs.", at: index), isSpace(index + 3) {
            return 3
        }
        return 0
    }

    private func unclearSeparatorLength(at index: Int) -> Int {
        switch characters[index] {
        case "&", "＆", "+", "＋", "，", "/", "／":
            return 1
        case ",":
            // A Latin comma splits before a space ("Tyler, The Creator") or
            // next to CJK ("五月天,孙燕姿"), never inside "10,000".
            return isSpace(index + 1) || isCJK(index - 1) || isCJK(index + 1) ? 1 : 0
        default:
            break
        }
        guard isSpace(index - 1) else {
            return 0
        }
        for word in ["and", "x"] where matchesWord(word, at: index) && isSpace(index + word.count) {
            return word.count
        }
        return 0
    }

    /// Whether `index` is inside the text and holds whitespace with more
    /// text beyond it, so a word separator never ends the credit ("Lil Nas X").
    private func isSpace(_ index: Int) -> Bool {
        index > 0 && index < characters.count - 1 && characters[index].isWhitespace
    }

    private func isCJK(_ index: Int) -> Bool {
        guard index >= 0, index < characters.count else {
            return false
        }
        return characters[index].unicodeScalars.contains(where: TextScript.isCJK)
    }

    private func matchesWord(_ word: String, at index: Int) -> Bool {
        matchesLowercaseASCII(word, in: characters, at: index)
    }
}
