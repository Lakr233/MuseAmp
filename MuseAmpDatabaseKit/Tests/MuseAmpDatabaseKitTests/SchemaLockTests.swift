//
//  SchemaLockTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing
@preconcurrency import WCDBSwift

/// Holds the first thread that builds `RaceRow`'s constraints until a
/// second one starts building them too (or a second passes), so two first
/// creations always overlap unless creation is serialized.
private enum ConstraintGate {
    static let lock = NSLock()
    nonisolated(unsafe) static var builds = 0
    static let secondBuild = DispatchSemaphore(value: 0)

    static func arrive() {
        let count = lock.withLock {
            builds += 1
            return builds
        }
        if count == 1 {
            _ = secondBuild.wait(timeout: .now() + 1)
        } else {
            secondBuild.signal()
        }
    }
}

private struct RaceRow: Codable, TableCodable {
    var id: String
    var value: String

    enum CodingKeys: String, CodingTableKey {
        typealias Root = RaceRow

        static let objectRelationalMapping = TableBinding(CodingKeys.self) {
            gatedPrimaryKey(id)
        }

        static func gatedPrimaryKey(_ key: CodingKeys) -> BindColumnConstraint {
            ConstraintGate.arrive()
            return BindColumnConstraint(key, isPrimary: true, isNotNull: true)
        }

        case id
        case value
    }
}

struct SchemaLockTests {
    @Test
    func `two databases creating one row type's first table at once build its constraints once`() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("SchemaLockTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let databases = ["a", "b"].map { WCDBSwift.Database(at: directory.appendingPathComponent("\($0).sqlite").path) }

        let failures = NSLock()
        nonisolated(unsafe) var errors: [String] = []
        let group = DispatchGroup()
        for database in databases {
            group.enter()
            Thread.detachNewThread {
                do {
                    try database.createTable("race_meta", of: RaceRow.self)
                    try database.insertOrReplace(RaceRow(id: "k", value: "v"), intoTable: "race_meta")
                } catch {
                    failures.withLock { errors.append("\(error)") }
                }
                group.leave()
            }
        }
        group.wait()

        #expect(errors.isEmpty)
        #expect(ConstraintGate.builds == 1)
        for database in databases {
            let sql = try database.getValue(on: Column(named: "sql"), fromTable: "sqlite_master", where: Column(named: "name") == "race_meta").stringValue
            #expect(sql.components(separatedBy: "PRIMARY KEY").count == 2)
            database.close()
        }
    }
}
