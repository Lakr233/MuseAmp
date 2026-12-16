//
//  ChineseVariantSupplement.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Traditional to Simplified Chinese, the one rule shared by artist identity
/// keys in the kit and search folding in the app.
///
/// ICU's `Hant-Hans` transform runs on one character at a time: on whole
/// strings ICU reads context, so a query and a title could fold differently.
/// A supplement table then maps the variants ICU leaves apart.
public enum ChineseVariantSupplement {
    /// Variants that ICU `Hant-Hans` leaves unchanged, mapped to the
    /// Simplified character they are matched as, plus forms outside the BMP
    /// that ICU gives but Simplified text does not use (噁 becomes 𫫇, which
    /// Simplified text writes 恶). Every value is a single BMP scalar.
    public static let simplifiedByVariant: [Unicode.Scalar: Unicode.Scalar] = [
        "妳": "你", "祂": "他", "牠": "它", "沈": "沉", "峯": "峰", "滙": "汇",
        "衹": "只", "祇": "只", "锺": "钟", "嶽": "岳", "囘": "回", "麪": "面",
        "痺": "痹", "甦": "苏", "擡": "抬", "糉": "粽", "鞦": "秋", "韆": "千",
        "矇": "蒙", "濛": "蒙", "懞": "蒙", "竚": "伫", "髣": "仿", "鬦": "斗",
        "拚": "拼", "馀": "余", "讬": "托", "\u{2BAC7}": "恶",
    ]

    /// The supplement alone: ``simplifiedByVariant`` for `scalar`, or
    /// `scalar` itself.
    public static func simplified(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        simplifiedByVariant[scalar] ?? scalar
    }

    /// Converts each Han character on its own with ICU `Hant-Hans`, then
    /// applies ``simplified(_:)``. Everything else is copied unchanged, so
    /// text without Han characters comes back as it was.
    ///
    /// ICU maps some BMP characters to scalars outside the BMP (for example
    /// U+50E4 to U+2B8B8), so the result can have more UTF-16 units than the
    /// input, never more scalars.
    public static func simplify(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: TextScript.isHan) else {
            return text
        }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            guard TextScript.isHan(scalar) else {
                result.append(scalar)
                continue
            }
            let converted = NSMutableString(string: String(scalar))
            CFStringTransform(converted, nil, "Hant-Hans" as CFString, false)
            for output in (converted as String).unicodeScalars {
                result.append(simplified(output))
            }
        }
        return String(result)
    }
}
