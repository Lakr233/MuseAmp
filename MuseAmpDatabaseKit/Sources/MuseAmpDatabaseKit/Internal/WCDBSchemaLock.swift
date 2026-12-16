//
//  WCDBSchemaLock.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// Serializes the kit's `create(table:)` sequences across every database
/// in the process. WCDB applies a `TableBinding`'s column constraints
/// lazily, on first use, without a lock: two first uses of one row type at
/// once run its configuration twice and generate `PRIMARY KEY ... PRIMARY
/// KEY` (or crash). Each store creates every table it uses before anyone
/// else can reach it, so holding this while creating makes that first use
/// happen on one thread.
enum WCDBSchemaLock {
    static let lock = NSLock()
}
