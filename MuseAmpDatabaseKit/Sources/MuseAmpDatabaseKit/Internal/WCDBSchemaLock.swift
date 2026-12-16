//
//  WCDBSchemaLock.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

enum WCDBSchemaLock {
    static let lock = NSLock()
}

extension WCDBSwift.Database {
    /// The only way the kit creates a table. WCDB applies a row type's
    /// column constraints in a lazy var on its first `create(table:)`,
    /// without a lock: two first creations at once (the state, index and
    /// catalog stores opening together share `MetaRow`) apply them twice,
    /// and SQLite rejects the table with "has more than one primary key".
    func createTable(_ name: String, of rootType: (some TableDecodable).Type) throws {
        try WCDBSchemaLock.lock.withLock {
            try create(table: name, of: rootType)
        }
    }
}
