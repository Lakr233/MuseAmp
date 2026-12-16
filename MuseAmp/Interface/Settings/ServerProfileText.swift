//
//  ServerProfileText.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Turns the text of a pasted or typed server profile into JSON data.
nonisolated enum ServerProfileText {
    private static let straightQuotes: [Character: Character] = [
        "\u{201C}": "\"", "\u{201D}": "\"", "\u{201E}": "\"", "\u{201F}": "\"", "\u{2033}": "\"", "\u{FF02}": "\"",
        "\u{2018}": "'", "\u{2019}": "'", "\u{201A}": "'", "\u{201B}": "'", "\u{2032}": "'", "\u{FF07}": "'",
    ]

    /// Notes, Messages and the system keyboard replace straight quotes with
    /// typographic ones, which JSON does not accept. Text that is valid JSON
    /// already is left alone, so a password may contain such a character.
    static func jsonData(from text: String) -> Data {
        let data = Data(text.utf8)
        guard (try? JSONSerialization.jsonObject(with: data)) == nil else {
            return data
        }
        return Data(String(text.map { straightQuotes[$0] ?? $0 }).utf8)
    }
}
