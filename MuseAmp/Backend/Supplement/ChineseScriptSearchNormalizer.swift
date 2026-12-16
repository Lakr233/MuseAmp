import Foundation

nonisolated enum ChineseScriptSearchNormalizer {
    enum Script {
        case simplified
        case traditional
    }

    static func convert(_ text: String, to script: Script) -> String {
        let transform: CFString = script == .simplified ? "Hant-Hans" as CFString : "Hans-Hant" as CFString
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, transform, false)
        return mutable as String
    }

    static func convertToSystemScript(_ text: String) -> String {
        guard let preferred = Locale.preferredLanguages.first else {
            return text
        }
        let locale = Locale(identifier: preferred)
        guard locale.language.languageCode?.identifier == "zh" else {
            return text
        }
        let script: Script = locale.language.script?.identifier == "Hant" ? .traditional : .simplified
        return convert(text, to: script)
    }

    static func searchForms(for text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return []
        }

        var orderedForms: [String] = []
        var seen: Set<String> = []

        for candidate in [trimmed, convert(trimmed, to: .simplified), convert(trimmed, to: .traditional)] {
            let key = canonicalSearchKey(candidate)
            if !key.isEmpty, seen.insert(key).inserted {
                orderedForms.append(candidate)
            }
        }

        return orderedForms
    }

    static func canonicalSearchKey(_ text: String) -> String {
        convert(text, to: .simplified)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
