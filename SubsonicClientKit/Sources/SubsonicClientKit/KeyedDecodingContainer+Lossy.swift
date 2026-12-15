//
//  KeyedDecodingContainer+Lossy.swift
//  SubsonicClientKit
//
//  Created by @Lakr233 on 2026/04/14.
//

import Foundation

extension KeyedDecodingContainer {
    func decodeLossyString(forKey key: Key) throws -> String {
        guard let value = decodeLossyStringIfPresent(forKey: key) else {
            throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "Missing string-compatible value"))
        }
        return value
    }

    func decodeLossyStringIfPresent(forKey key: Key) -> String? {
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Int64.self, forKey: key) {
            return String(value)
        }
        return nil
    }

    func decodeLossyIntegerIfPresent<T: FixedWidthInteger & Decodable>(forKey key: Key) -> T? {
        if let value = try? decodeIfPresent(T.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(String.self, forKey: key) {
            return T(value)
        }
        return nil
    }
}
