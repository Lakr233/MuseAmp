//
//  QueryChunking.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

enum QueryChunking {
    /// SQLite limits bound parameters per statement; 500 stays well below
    /// every build's limit.
    static let maximumIDsPerQuery = 500

    /// The distinct IDs, split into groups small enough for one `IN (...)`.
    static func chunks(of ids: some Collection<String>) -> [[String]] {
        let unique = Array(Set(ids))
        return stride(from: 0, to: unique.count, by: maximumIDsPerQuery).map {
            Array(unique[$0 ..< min($0 + maximumIDsPerQuery, unique.count)])
        }
    }
}
